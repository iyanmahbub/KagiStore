#!/usr/bin/env python3
"""Parse every Swift source in the repository with a real Swift grammar.

`make check` cannot compile Swift on a machine without Xcode, so a broken edit
— an unbalanced brace, a half-applied refactor, a duplicated type — can reach a
pull request with every existing check still green. This script closes that gap
by parsing each Swift file with the `tree-sitter-swift` grammar and reporting:

* syntax errors the grammar cannot derive (`ERROR` nodes and missing tokens);
* the same top-level type declared twice inside one module, which Swift rejects
  as an invalid redeclaration.

The grammar is an optional developer dependency, so the script exits 0 with an
explicit notice when it is not installed. Pass `--strict` (CI) to make a missing
grammar a failure instead.

This is a syntax gate, not a type checker. A clean run means the Swift sources
parse; it does not mean they compile.
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Callable, Iterable, Sequence

REPO_ROOT = Path(__file__).resolve().parents[1]
BASELINE_PATH = REPO_ROOT / "scripts" / "swift_syntax_baseline.json"

#: Directories that never contain first-party Swift sources.
SKIP_DIRS = {
    ".git",
    ".build",
    "build",
    "DerivedData",
    "dist",
    "node_modules",
    "__pycache__",
    ".venv",
    "vendor",
    ".research",
}

#: Module boundaries, matching the Xcode targets and
#: `KagiStoreKit/Package.swift`. Two files that declare the same top-level type
#: are only a redeclaration when they belong to the same module, so this mapping
#: has to be explicit. The longest matching prefix wins.
MODULE_ROOTS: dict[str, tuple[str, ...]] = {
    "KagiStoreKit": ("KagiStoreKit/Sources", "KagiStoreKit/Tools"),
    "KagiStore": ("KagiStore",),
    "Extensions": (
        "Extensions/AppIntents",
        "Extensions/Share",
        "Extensions/Widgets",
        "Extensions/PacketTunnel",
    ),
    "KagiStoreKitTests": ("KagiStoreKit/Tests",),
    "KagiStoreTests": ("KagiStoreTests",),
    "KagiStoreUITests": ("KagiStoreUITests",),
}

#: The grammar emits one node type for `class`, `struct`, `enum`, `protocol`,
#: `actor`, and `extension`; the leading keyword distinguishes them.
TYPE_DECLARATION = "class_declaration"

#: Declarations that introduce a module-scope name.
DECLARATION_KEYWORDS = {"class", "struct", "enum", "protocol", "actor", "extension"}

#: `extension` may legitimately repeat a name, so it is never a redeclaration.
REPEATABLE_KEYWORDS = {"extension"}

#: Access modifiers that scope a name to its own file. Swift allows two files in
#: one module to declare top-level `private` types with the same name, so those
#: never count as redeclarations.
FILE_SCOPED_MODIFIERS = {"private", "fileprivate"}

Parsed = Callable[[bytes], object]


@dataclass(frozen=True)
class Finding:
    """One problem found in one file.

    `notice` findings are reported but do not fail the gate. They exist for
    conditions that are not defects in the repository: a baseline entry that a
    newer grammar has made unnecessary, or an entry whose file was deleted. Both
    still print, because a baseline that rots silently is worse than one that
    makes noise.
    """

    path: str
    line: int
    message: str
    notice: bool = False

    def format(self) -> str:
        if self.notice:
            return f"[swift-notice] {self.path}:{self.line}: {self.message}"
        return f"[swift] {self.path}:{self.line}: {self.message}"


@dataclass(frozen=True)
class Declaration:
    """A top-level type name declared at file scope."""

    name: str
    line: int
    repeatable: bool
    #: True when the declaration sits inside a `#if` region. Two declarations of
    #: one name in different compilation branches are not a redeclaration.
    conditional: bool = False


def _conditional_lines(source: bytes) -> set[int]:
    """1-based line numbers that sit inside a `#if`/`#elseif`/`#else` region.

    Swift's conditional compilation is a preprocessor concern the grammar does
    not model, so `#if canImport(Darwin) ... #else ... #endif` produces two
    declarations of the same type in one file. Neither is a redeclaration: only
    one branch is ever compiled. Tracking the region lets the duplicate check
    stay strict everywhere else.
    """
    inside: set[int] = set()
    depth = 0
    for number, raw_line in enumerate(source.splitlines(), start=1):
        directive = raw_line.decode("utf-8", errors="replace").lstrip()
        if directive.startswith("#if"):
            depth += 1
            continue
        if directive.startswith("#endif"):
            depth = max(0, depth - 1)
            continue
        if directive.startswith("#elseif") or directive.startswith("#else"):
            if depth:
                inside.add(number)
            continue
        if depth:
            inside.add(number)
    return inside


@dataclass
class FileAnalysis:
    """What parsing one file produced."""

    findings: list[Finding]
    declarations: list[Declaration]
    #: True when a grammar error in this file is covered by the baseline.
    covered_by_baseline: bool = False


class FindingCollector:
    """Accumulate findings, keyed so repeats cannot double-report."""

    def __init__(self) -> None:
        self._seen: set[tuple[str, int, str]] = set()
        self.findings: list[Finding] = []

    def add(self, path: str, line: int, message: str, notice: bool = False) -> None:
        key = (path, line, message)
        if key in self._seen:
            return
        self._seen.add(key)
        self.findings.append(Finding(path, line, message, notice))


def swift_files(root: Path = REPO_ROOT) -> list[Path]:
    """Every first-party Swift file, sorted, skipping build output."""
    files: list[Path] = []
    for path in root.rglob("*.swift"):
        if not path.is_file():
            continue
        if any(part in SKIP_DIRS for part in path.relative_to(root).parts):
            continue
        files.append(path)
    return sorted(files)


def module_for(path: Path, root: Path = REPO_ROOT) -> str | None:
    """The module a Swift file belongs to, or None when it maps to none.

    SwiftPM package manifests are not part of any target's sources, but each
    manifest compiles as its own program, so it gets a private namespace keyed
    by the package directory.
    """
    try:
        relative = path.relative_to(root).as_posix()
    except ValueError:
        return None
    if path.name == "Package.swift":
        return f"package:{path.parent.relative_to(root).as_posix()}"
    best: tuple[int, str] | None = None
    for module, prefixes in MODULE_ROOTS.items():
        for prefix in prefixes:
            if relative == prefix or relative.startswith(prefix + "/"):
                if best is None or len(prefix) > best[0]:
                    best = (len(prefix), module)
    return best[1] if best else None


def load_baseline(path: Path = BASELINE_PATH) -> dict[str, str]:
    """Grammar baseline: files that use a construct the grammar cannot parse.

    Every entry must carry a reason, and a stale entry — a file that now parses
    cleanly — is itself a finding, so the list cannot rot silently.
    """
    if not path.is_file():
        return {}
    try:
        raw = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise SystemExit(f"swift_syntax: cannot read baseline: {error}") from error
    files = raw.get("files") if isinstance(raw, dict) else None
    if not isinstance(files, dict):
        raise SystemExit("swift_syntax: baseline must be an object with a 'files' map")
    baseline: dict[str, str] = {}
    for key, value in files.items():
        if not isinstance(key, str) or not isinstance(value, str) or not value.strip():
            raise SystemExit(f"swift_syntax: baseline entry {key!r} needs a written reason")
        baseline[key] = value
    return baseline


def _text(source: bytes, node: object) -> str:
    return source[node.start_byte : node.end_byte].decode("utf-8", errors="replace")


def _is_file_scoped(node: object) -> bool:
    """True when a declaration's modifiers scope it to its own file."""
    for child in node.children:
        if child.type != "modifiers":
            continue
        for modifier in child.children:
            for token in modifier.children:
                if token.type in FILE_SCOPED_MODIFIERS:
                    return True
    return False


def _keyword(node: object) -> str | None:
    for child in node.children:
        if child.type in DECLARATION_KEYWORDS:
            return child.type
    return None


def _declared_name(source: bytes, node: object) -> str | None:
    for child in node.children:
        if child.type == "type_identifier":
            text = _text(source, child).strip()
            if text:
                return text
    return None


def first_error_line(node: object) -> int | None:
    """Breadth-first search for the first `ERROR` or missing node."""
    queue = [node]
    while queue:
        current = queue.pop(0)
        if current.type == "ERROR" or current.is_missing:
            return current.start_point[0] + 1
        queue.extend(current.children)
    return None


def analyze_source(
    relative: str,
    source: bytes,
    parse: Parsed,
    baseline: dict[str, str] | None = None,
) -> FileAnalysis:
    """Parse one source and report syntax findings plus its top-level types.

    A file with a grammar error is either reported or, when the baseline covers
    it, suppressed — but its declarations are never trusted in either case,
    because a partially parsed tree cannot be read for names.
    """
    baseline = baseline or {}
    collector = FindingCollector()
    root = parse(source).root_node

    if first_error_line(root) is not None:
        reason = baseline.get(relative)
        if reason is None:
            collector.add(
                relative,
                first_error_line(root) or 0,
                "syntax error the Swift grammar cannot derive",
            )
            return FileAnalysis(collector.findings, [])
        return FileAnalysis(collector.findings, [], covered_by_baseline=True)

    declarations: list[Declaration] = []
    conditional_lines = _conditional_lines(source)
    for child in root.children:
        if child.type != TYPE_DECLARATION:
            continue
        keyword = _keyword(child)
        if keyword is None or _is_file_scoped(child):
            continue
        name = _declared_name(source, child)
        if name is None:
            continue
        line = child.start_point[0] + 1
        declarations.append(
            Declaration(
                name=name,
                line=line,
                repeatable=keyword in REPEATABLE_KEYWORDS,
                conditional=line in conditional_lines,
            )
        )
    return FileAnalysis(collector.findings, declarations)


def collect(
    files: Sequence[Path],
    parse: Parsed,
    baseline: dict[str, str] | None = None,
    root: Path = REPO_ROOT,
) -> list[Finding]:
    """Run every check across `files` and return sorted findings."""
    baseline = baseline or {}
    collector = FindingCollector()
    declarations: dict[tuple[str, str], list[tuple[str, int, bool]]] = {}
    parsed_paths: set[str] = set()
    covered: set[str] = set()

    for path in files:
        relative = path.relative_to(root).as_posix()
        try:
            source = path.read_bytes()
        except OSError as error:
            collector.add(relative, 0, f"unreadable source: {error}")
            continue
        parsed_paths.add(relative)
        analysis = analyze_source(relative, source, parse, baseline)
        if analysis.covered_by_baseline:
            covered.add(relative)
        for finding in analysis.findings:
            collector.add(finding.path, finding.line, finding.message)
        if analysis.covered_by_baseline:
            continue
        module = module_for(path, root)
        if module is None:
            continue
        for declaration in analysis.declarations:
            if declaration.repeatable:
                continue
            declarations.setdefault((module, declaration.name), []).append(
                (relative, declaration.line, declaration.conditional)
            )

    for (module, name), locations in sorted(declarations.items()):
        if len(locations) < 2:
            continue
        if any(conditional for _, _, conditional in locations):
            # At least one declaration lives behind `#if`, so the two are not
            # necessarily compiled together.
            continue
        first_path, first_line = locations[0][0], locations[0][1]
        others = ", ".join(f"{path}:{line}" for path, line, _ in locations[1:])
        collector.add(
            first_path,
            first_line,
            f"'{name}' is declared more than once in module {module} (also {others})",
        )

    for relative, reason in sorted(baseline.items()):
        if relative not in parsed_paths:
            collector.add(
                relative,
                0,
                f"baseline entry names a file that no longer exists ({reason})",
                notice=True,
            )
        elif relative not in covered:
            collector.add(
                relative,
                0,
                f"baseline entry is stale: the file now parses cleanly ({reason})",
                notice=True,
            )

    return sorted(collector.findings, key=lambda item: (item.path, item.line, item.message))


def _load_parser() -> Parsed | None:
    """The grammar from `tree-sitter-swift`, or None when unavailable."""
    try:
        from tree_sitter import Language, Parser
        import tree_sitter_swift
    except ImportError:
        return None
    parser = Parser(Language(tree_sitter_swift.language()))

    def parse(source: bytes) -> object:
        return parser.parse(source)

    return parse


def main(argv: Iterable[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--strict",
        action="store_true",
        help="fail when the Swift grammar is not installed (use in CI)",
    )
    parser.add_argument(
        "--baseline",
        type=Path,
        default=BASELINE_PATH,
        help="grammar baseline file",
    )
    args = parser.parse_args(list(argv) if argv is not None else None)

    parse = _load_parser()
    if parse is None:
        if args.strict:
            print(
                "swift_syntax: the Swift grammar is required in strict mode "
                "(pip install tree-sitter tree-sitter-swift)",
                file=sys.stderr,
            )
            return 1
        print(
            "swift_syntax: skipped (install 'tree-sitter' and 'tree-sitter-swift' "
            "to parse Swift sources)"
        )
        return 0

    files = swift_files()
    findings = collect(files, parse, load_baseline(args.baseline))
    unassigned = [
        path.relative_to(REPO_ROOT).as_posix()
        for path in files
        if module_for(path) is None
    ]
    for finding in findings:
        print(finding.format())
    for relative in unassigned:
        print(f"[swift] {relative}:0: no module mapping in scripts/swift_syntax.py")
    errors = [finding for finding in findings if not finding.notice]
    notices = [finding for finding in findings if finding.notice]
    if errors or unassigned:
        print(
            f"\nswift_syntax: {len(errors)} finding(s) across {len(files)} "
            f"Swift file(s), {len(unassigned)} unmapped file(s)"
            + (f", {len(notices)} notice(s)" if notices else "")
        )
        return 1
    summary = f"swift_syntax: {len(files)} Swift file(s) parsed, no errors"
    if notices:
        summary += f" ({len(notices)} baseline notice(s))"
    print(summary)
    return 0


if __name__ == "__main__":
    sys.exit(main())
