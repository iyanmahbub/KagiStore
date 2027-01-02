"""Tests for the Swift call shapes that cannot compile.

These are not style checks. Each shape below was a real compiler error in this
repository, invisible to a parser that does not type-check:

* `frame(width:minHeight:alignment:)` names parameters from two different
  SwiftUI `frame` overloads, so the call has an "extra argument".
* A throwing call passed straight into an assertion's boolean autoclosure -
  `XCTAssertFalse(FileManager.default.contentsOfDirectory(atPath:))` - cannot
  throw, because that autoclosure is not throwing; `XCTAssertEqual` and
  `XCTAssertThrowsError` take throwing autoclosures and are fine.
* Swift requires a call's labelled arguments in declaration order, and a call
  that reorders them does not compile. Five call sites in this repository got
  that wrong in five different files.

The detectors are exercised against fixture sources so a check that silently
stopped matching would fail here rather than pass the repository.
"""

from __future__ import annotations

import functools
import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent

SWIFT_ROOTS = (REPO_ROOT / "KagiStore", REPO_ROOT / "KagiStoreKit",
               REPO_ROOT / "KagiStoreTests", REPO_ROOT / "Extensions")

# `frame` parameters that belong to one overload or the other, never both.
FIXED_DIMENSIONS = ("width", "height")
FLEXIBLE_DIMENSIONS = ("minWidth", "idealWidth", "maxWidth", "minHeight",
                       "idealHeight", "maxHeight")
FRAME_ORDER = FLEXIBLE_DIMENSIONS + ("alignment",)

# Assertions whose boolean autoclosure does not accept a throwing expression.
NON_THROWING_ASSERTIONS = ("XCTAssertTrue(", "XCTAssertFalse(", "XCTAssertNil(",
                           "XCTAssertNotNil(", "XCTAssertGreaterThan(",
                           "XCTAssertLessThan(")

# Foundation entry points in this repository that can throw.
THROWING_CALLS = ("contentsOfDirectory(atPath:", "contentsOfDirectory(at:",
                  "Data(contentsOf:", "String(contentsOf:",
                  "attributesOfItem(atPath:", "FileManager.default.removeItem(",
                  "FileManager.default.createDirectory(")


def balanced_call(text: str, start: int) -> str:
    """The text of the call whose first bracket is at or after `start`."""
    opener = min(index for index in (text.find("(", start), text.find("[", start),
                                     text.find("{", start))
                  if index >= 0)
    depth = 0
    for position in range(opener, len(text)):
        character = text[position]
        if character in "([{":
            depth += 1
        elif character in ")]}":
            depth -= 1
            if depth == 0:
                return text[start:position + 1]
    return text[start:]


def first_argument(call: str) -> str:
    """Everything before the first top-level comma of a call's argument list."""
    depth = 0
    argument = ""
    for character in call[call.index("(") + 1:]:
        if character in "([{":
            depth += 1
        elif character in ")]}":
            if depth == 0:
                break
            depth -= 1
        elif character == "," and depth == 0:
            break
        argument += character
    return argument


def top_level_parts(call: str) -> list[str]:
    """The call's argument (or parameter) list split at its top-level commas."""
    depth = 0
    current = ""
    parts = []
    for character in call[call.index("(") + 1:]:
        if character in "([{":
            depth += 1
        elif character in ")]}":
            if depth == 0:
                parts.append(current)
                break
            depth -= 1
        elif character == "," and depth == 0:
            parts.append(current)
            current = ""
            continue
        current += character
    return parts


def labelled_arguments(call: str) -> list[str]:
    """The argument labels used at the call's top level, in source order."""
    parts = top_level_parts(call)
    labels = []
    for part in parts:
        match = re.match(r"\s*([A-Za-z]+)\s*:", part)
        if match:
            labels.append(match.group(1))
    return labels


def frame_calls(text: str) -> list[tuple[int, list[str]]]:
    """Every `.frame(...)` call in `text`, with its line number and labels."""
    calls = []
    for match in re.finditer(r"\.frame\(", text):
        call = balanced_call(text, match.start())
        calls.append((text.count("\n", 0, match.start()) + 1,
                      labelled_arguments(call)))
    return calls


def mixed_frame_calls(text: str) -> list[tuple[int, list[str], str]]:
    """`frame` calls that mix dimensions from both overloads, or misorder them."""
    problems = []
    for line, labels in frame_calls(text):
        fixed = [label for label in labels if label in FIXED_DIMENSIONS]
        flexible = [label for label in labels if label in FLEXIBLE_DIMENSIONS]
        if fixed and flexible:
            problems.append((line, labels, "mixes fixed and flexible dimensions"))
            continue
        if flexible:
            positions = [FRAME_ORDER.index(label) for label in flexible]
            if positions != sorted(positions):
                problems.append((line, labels, "orders flexible dimensions wrongly"))
    return problems


def throwing_calls_inside_assertions(text: str) -> list[tuple[int, str, str]]:
    """Assertions whose first argument calls something that throws, without `try`."""
    problems = []
    for assertion in NON_THROWING_ASSERTIONS:
        for match in re.finditer(re.escape(assertion), text):
            call = balanced_call(text, match.start())
            argument = first_argument(call)
            for throwing in THROWING_CALLS:
                if throwing in argument and "try " not in argument:
                    offset = match.start() + call.index(throwing)
                    problems.append(
                        (text.count("\n", 0, offset) + 1, assertion, throwing))
    return problems


@functools.lru_cache(maxsize=None)
def source_text(path: Path) -> str:
    """One read per file: the checks below all walk the same sources."""
    return path.read_text(encoding="utf-8", errors="ignore")


def swift_sources() -> list[Path]:
    sources = []
    for root in SWIFT_ROOTS:
        if root.is_dir():
            sources.extend(sorted(root.rglob("*.swift")))
    return sources


class FrameOverloadTests(unittest.TestCase):
    def test_the_repository_uses_one_frame_overload_per_call(self) -> None:
        problems = []
        for source in swift_sources():
            for line, labels, reason in mixed_frame_calls(source_text(source)):
                problems.append(f"{source.relative_to(REPO_ROOT)}:{line} "
                                f"{labels} - {reason}")
        self.assertEqual(problems, [], "\n".join(problems))

    def test_a_mixed_frame_call_is_reported(self) -> None:
        source = "        .frame(width: 220, minHeight: 64, alignment: .leading)\n"
        self.assertEqual([(1, ["width", "minHeight", "alignment"],
                           "mixes fixed and flexible dimensions")],
                         mixed_frame_calls(source))

    def test_a_valid_frame_call_is_accepted(self) -> None:
        for source in (
            ".frame(width: 220, height: 64)\n",
            ".frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)\n",
            ".frame(minHeight: 144, alignment: .topLeading)\n",
            ".frame(width: 28)\n",
        ):
            self.assertEqual([], mixed_frame_calls(source), source)

    def test_flexible_dimensions_in_the_wrong_order_are_reported(self) -> None:
        source = ".frame(minHeight: 40, maxWidth: .infinity)\n"
        self.assertEqual([(1, ["minHeight", "maxWidth"],
                           "orders flexible dimensions wrongly")],
                         mixed_frame_calls(source))


class AssertionAutoclosureTests(unittest.TestCase):
    def test_no_assertion_wraps_a_throwing_call(self) -> None:
        problems = []
        for source in swift_sources():
            for line, assertion, throwing in throwing_calls_inside_assertions(
                    source_text(source)):
                problems.append(f"{source.relative_to(REPO_ROOT)}:{line} "
                                f"{assertion}{throwing}")
        self.assertEqual(problems, [], "\n".join(problems))

    def test_a_throwing_directory_listing_inside_an_assertion_is_reported(self) -> None:
        source = (
            "    XCTAssertFalse(\n"
            "        FileManager.default.contentsOfDirectory(atPath: directory.path)\n"
            "            .contains(where: { $0.hasPrefix(\".tmp\") }))\n")
        self.assertEqual([(2, "XCTAssertFalse(",
                           "contentsOfDirectory(atPath:")],
                         throwing_calls_inside_assertions(source))

    def test_listing_before_the_assertion_is_accepted(self) -> None:
        source = (
            "    let leftovers = try FileManager.default.contentsOfDirectory(\n"
            "        atPath: directory.path)\n"
            "    XCTAssertFalse(leftovers.contains(where: { $0.hasPrefix(\".tmp\") }))\n")
        self.assertEqual([], throwing_calls_inside_assertions(source))

    def test_an_assertion_that_takes_a_throwing_autoclosure_is_accepted(self) -> None:
        # XCTAssertEqual and XCTAssertThrowsError do accept a throwing expression.
        source = (
            "    XCTAssertEqual(try Data(contentsOf: destination), priorBytes)\n"
            "    XCTAssertThrowsError(try store.load())\n")
        self.assertEqual([], throwing_calls_inside_assertions(source))


def declaration_labels(call: str) -> list[str]:
    """Labels declared by a call's parameter list, dropping unlabelled ones."""
    return [label for label in labelled_arguments(call) if label != "_"]


def brace_block(text: str, start: int) -> str:
    """The braced block that begins at or after `start`."""
    opening = text.index("{", start)
    depth = 0
    for position in range(opening, len(text)):
        if text[position] == "{":
            depth += 1
        elif text[position] == "}":
            depth -= 1
            if depth == 0:
                return text[opening:position + 1]
    return text[opening:]


def initializer_labels(text: str) -> dict[str, list[list[str]]]:
    """Every type declared in `text`, with the labels of its `init` parameters."""
    declared: dict[str, list[list[str]]] = {}
    for match in re.finditer(r"\b(struct|class|actor|enum)\s+([A-Za-z_][A-Za-z0-9_]*)", text):
        body = brace_block(text, match.end())
        for initializer in re.finditer(r"\binit\s*\(", body):
            call = balanced_call(body, initializer.start())
            declared.setdefault(match.group(2), []).append(
                declaration_labels(call))
    return declared


def function_labels(text: str) -> dict[str, list[list[str]]]:
    """Every `func` declared in `text`, with the labels of its parameters."""
    declared: dict[str, list[list[str]]] = {}
    for match in re.finditer(r"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", text):
        call = balanced_call(text, match.start())
        declared.setdefault(match.group(1), []).append(declaration_labels(call))
    return declared


def out_of_order_arguments(
    declarations: dict[str, list[list[str]]], text: str
) -> list[tuple[int, str, list[str]]]:
    """Calls in `text` that reorder the labels of the callee they name."""
    problems = []
    # One pass to find which declared names this file even mentions as a call.
    called = {match.group(1) for match in re.finditer(
        r"(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)\s*\(", text)}
    for name, variants in declarations.items():
        if name not in called:
            # Most declarations are never called in most files.
            continue
        # Any receiver: a call is `make(...)`, `Self.make(...)` or `Store.make(...)`,
        # and the order rule is the same for all three.
        pattern = r"(?<![A-Za-z0-9_])" + re.escape(name) + r"\s*\("
        for match in re.finditer(pattern, text):
            before = text[max(0, match.start() - 12):match.start()]
            if re.search(r"(struct|class|actor|enum|func|init)\s+$", before):
                continue
            call = balanced_call(text, match.start())
            used = labelled_arguments(call)
            if len(used) < 2:
                continue
            # Exactly one overload has to account for every label the call passes;
            # if two do, the call is skipped rather than guessed at.
            candidates = [variant for variant in variants
                          if set(used) <= set(variant)]
            if len(candidates) != 1 or len(candidates[0]) < 2:
                continue
            order = candidates[0]
            positions = [order.index(label) for label in used]
            if positions != sorted(positions):
                problems.append(
                    (text.count("\n", 0, match.start()) + 1, name, used))
    return problems


# Parameters the repository declares `@escaping @Sendable`: the closure runs off
# the thread that made the call, so it cannot mutate a `var` captured from the
# enclosing scope. Swift 6 rejects that capture as "mutation of captured var in
# concurrently-executing code", which is exactly how one download test failed
# the build once the suite finally compiled.
CAPTURED_MUTATIONS = r"\+=|-=|\.append\(|\.insert\(|\.removeAll\(|=(?!=)"


def sendable_labels(call: str) -> set[str]:
    """Labels of the parameters whose declaration takes an escaping @Sendable closure."""
    labels = set()
    for part in top_level_parts(call):
        if "@Sendable" not in part or "@escaping" not in part:
            continue
        # A `@MainActor` closure shares the actor's isolation, so mutating
        # main-actor state inside it is legal; only unisolated callbacks are.
        if "@MainActor" in part:
            continue
        match = re.search(r"([A-Za-z_][A-Za-z0-9_]*)\s*:", part)
        if match:
            labels.add(match.group(1))
    return labels


def sendable_parameters(text: str) -> dict[str, set[str]]:
    """Every `func` declared in `text` that takes an escaping @Sendable closure."""
    declared: dict[str, set[str]] = {}
    for match in re.finditer(r"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", text):
        labels = sendable_labels(balanced_call(text, match.start()))
        if labels:
            declared.setdefault(match.group(1), set()).update(labels)
    return declared


def sendable_trailing_labels(text: str) -> dict[str, set[str]]:
    """Labels of callbacks that a `func` in `text` declares last, so a trailing
    closure binds to it. The other parameters may be main-actor callbacks, which
    are safe to mutate from, so they must not make a trailing closure count."""
    declared: dict[str, set[str]] = {}
    for match in re.finditer(r"\bfunc\s+([A-Za-z_][A-Za-z0-9_]*)\s*\(", text):
        parts = top_level_parts(balanced_call(text, match.start()))
        parts = [part for part in parts if part.strip()]
        if not parts:
            continue
        labels = sendable_labels("(" + parts[-1] + ")")
        if labels:
            declared.setdefault(match.group(1), set()).update(labels)
    return declared


# Statements whose `{` after a call is their own body, not the call's trailing
# closure: `if case .failure(let error) = Resolver.validate(...) { ... }`.
CONTROL_KEYWORDS = ("if", "guard", "while", "for", "switch", "catch", "case")


def call_span(text: str, start: int) -> str:
    """The call at `start`, including a trailing closure when it has one."""
    call = balanced_call(text, start)
    end = start + len(call)
    if not call.rstrip().endswith(")"):
        return call
    line_start = text.rfind("\n", 0, start) + 1
    statement = text[line_start:start].strip()
    if statement.split(" ")[0] in CONTROL_KEYWORDS:
        return call
    rest = end
    while rest < len(text) and text[rest].isspace():
        rest += 1
    if rest < len(text) and text[rest] == "{":
        call += text[end:rest] + brace_block(text, rest)
    return call


def enclosing_opening_brace(text: str, position: int) -> int:
    """The `{` that opens the block containing `position`, or -1."""
    depth = 0
    for index in range(position, -1, -1):
        character = text[index]
        if character == "}":
            depth += 1
        elif character == "{":
            if depth == 0:
                return index
            depth -= 1
    return -1


def trailing_closure_start(call: str) -> int:
    """Index in `call` where a trailing closure begins, or -1."""
    depth = 0
    for index in range(call.index("("), len(call)):
        if call[index] == "(":
            depth += 1
        elif call[index] == ")":
            depth -= 1
            if depth == 0:
                return call.find("{", index)
    return -1


def captured_mutations(
    sendable: dict[str, set[str]], text: str,
    trailing: dict[str, set[str]] | None = None
) -> list[tuple[int, str, str]]:
    """Closures that mutate a `var` they captured, inside an escaping callback."""
    variables = {match.group(1) for match in
                 re.finditer(r"\bvar\s+([A-Za-z_][A-Za-z0-9_]*)\s*[:=]", text)}
    if not variables or not sendable:
        return []
    if trailing is None:
        trailing = sendable_trailing_labels(text)
    called = {match.group(1) for match in re.finditer(
        r"(?<![A-Za-z0-9_])([A-Za-z_][A-Za-z0-9_]*)\s*\(", text)}
    problems = []
    for name, labels in sendable.items():
        if not labels or name not in called:
            continue
        # Any receiver: `bytes(` and `client.bytes(` are both calls.
        pattern = r"(?<![A-Za-z0-9_])" + re.escape(name) + r"\s*\("
        for match in re.finditer(pattern, text):
            before = text[max(0, match.start() - 12):match.start()]
            if re.search(r"(func|init)\s+$", before):
                continue
            call = call_span(text, match.start())
            arguments = match.start() + call.index("(")
            trailing_start = trailing_closure_start(call)
            for variable in sorted(variables):
                # `.append(...)` on a `let` recorder is a class call, not a
                # mutation: only a captured `var` can be mutated in place.
                if re.search(r"\b(let)\s+" + re.escape(variable) + r"\s*[:=(]",
                             text[:match.start()]) and not re.search(
                                 r"\bvar\s+" + re.escape(variable) + r"\s*[:=]",
                                 text[:match.start()]):
                    continue
                for hit in re.finditer(
                        r"(?<![A-Za-z0-9_.])" + re.escape(variable)
                        + r"\s*(?:" + CAPTURED_MUTATIONS + r")", call):
                    position = match.start() + hit.start()
                    opening = enclosing_opening_brace(text, position)
                    if opening < arguments:
                        continue
                    if trailing_start >= 0 and opening >= match.start() + trailing_start:
                        # A trailing closure binds to the declaration's last
                        # parameter; it is only unsafe when that one is an
                        # unisolated @Sendable callback.
                        if not trailing.get(name):
                            continue
                    # A `var` declared inside this same closure is local, not captured.
                    declared_at = None
                    for declaration in re.finditer(
                            r"\bvar\s+" + re.escape(variable) + r"\s*[:=]", text[:position]):
                        declared_at = declaration.start()
                    if declared_at is not None and declared_at > opening:
                        continue
                    problems.append(
                        (text.count("\n", 0, position) + 1, name, variable))
    return problems


@functools.lru_cache(maxsize=None)
def repository_sendable_parameters() -> dict[str, set[str]]:
    """Escaping @Sendable callbacks declared anywhere in the Swift roots."""
    declared: dict[str, set[str]] = {}
    for source in swift_sources():
        for name, labels in sendable_parameters(source_text(source)).items():
            declared.setdefault(name, set()).update(labels)
    return declared


@functools.lru_cache(maxsize=None)
def repository_declarations() -> tuple[dict[str, list[list[str]]], dict[str, list[list[str]]]]:
    """Initializer and function labels declared anywhere in the Swift roots."""
    initializers: dict[str, list[list[str]]] = {}
    functions: dict[str, list[list[str]]] = {}
    for source in swift_sources():
        text = source_text(source)
        for name, variants in initializer_labels(text).items():
            initializers.setdefault(name, []).extend(variants)
        for name, variants in function_labels(text).items():
            functions.setdefault(name, []).extend(variants)
    return initializers, functions


class ArgumentOrderTests(unittest.TestCase):
    def test_calls_pass_labelled_arguments_in_declaration_order(self) -> None:
        initializers, functions = repository_declarations()
        problems = []
        for source in swift_sources():
            text = source_text(source)
            for line, name, used in (out_of_order_arguments(initializers, text)
                                     + out_of_order_arguments(functions, text)):
                problems.append(f"{source.relative_to(REPO_ROOT)}:{line} "
                                f"{name}({', '.join(used)})")
        self.assertEqual([], sorted(set(problems)), "\n".join(sorted(set(problems))))

    def test_a_reordered_initializer_is_reported(self) -> None:
        declaration = (
            "struct Request {\n"
            "    init(source: Int, channel: Int, overrides: [String: Int] = [:],\n"
            "         workspace: Int) {}\n"
            "}\n")
        call = "    let request = Request(source: 1, channel: 2, workspace: 3, overrides: [:])\n"
        problems = out_of_order_arguments(initializer_labels(declaration), call)
        self.assertEqual([(1, "Request", ["source", "channel", "workspace", "overrides"])],
                         problems)

    def test_declaration_order_is_accepted(self) -> None:
        declaration = (
            "struct Request {\n"
            "    init(source: Int, channel: Int, overrides: [String: Int] = [:],\n"
            "         workspace: Int) {}\n"
            "}\n")
        call = "    let request = Request(source: 1, channel: 2, overrides: [:], workspace: 3)\n"
        self.assertEqual([], out_of_order_arguments(initializer_labels(declaration), call))

    def test_a_reordered_function_call_is_reported(self) -> None:
        declaration = "    static func make(name: String, extra: String = \"\", prefix: [String]) {}\n"
        call = "    let made = Self.make(name: \"x\", prefix: [\"p\"], extra: \"\")\n"
        problems = out_of_order_arguments(function_labels(declaration), call)
        self.assertEqual([(1, "make", ["name", "prefix", "extra"])], problems)


class SendableCaptureTests(unittest.TestCase):
    DECLARATION = (
        "protocol Client {\n"
        "    func bytes(\n"
        "        for request: Int, limit: Int,\n"
        "        onChunk: @escaping @Sendable (Int, Int) -> Void\n"
        "    ) async throws -> Int\n"
        "}\n")

    def test_the_repository_never_mutates_a_captured_var_in_a_callback(self) -> None:
        sendable = repository_sendable_parameters()
        problems = []
        for source in swift_sources():
            for line, name, variable in captured_mutations(sendable, source_text(source)):
                problems.append(f"{source.relative_to(REPO_ROOT)}:{line} "
                                f"{name}(...) closure mutates captured {variable}")
        self.assertEqual([], sorted(set(problems)), "\n".join(sorted(set(problems))))

    def test_a_captured_var_mutated_in_a_callback_is_reported(self) -> None:
        source = self.DECLARATION + (
            "    var received = 0\n"
            "    _ = try await client.bytes(for: 1, limit: 2) { chunk, _ in\n"
            "        received += chunk\n"
            "    }\n")
        self.assertEqual([(9, "bytes", "received")],
                         captured_mutations(sendable_parameters(source), source))

    def test_a_local_var_mutated_in_the_callback_is_accepted(self) -> None:
        source = self.DECLARATION + (
            "    _ = try await client.bytes(for: 1, limit: 2) { chunk, _ in\n"
            "        var pieces: [Int] = []\n"
            "        pieces.append(chunk)\n"
            "    }\n")
        self.assertEqual([], captured_mutations(sendable_parameters(source), source))

    def test_a_thread_safe_recorder_is_accepted(self) -> None:
        source = self.DECLARATION + (
            "    let received = Recorder()\n"
            "    _ = try await client.bytes(for: 1, limit: 2) { chunk, _ in\n"
            "        received.append(chunk)\n"
            "    }\n")
        self.assertEqual([], captured_mutations(sendable_parameters(source), source))

    def test_a_mutation_outside_the_callback_is_accepted(self) -> None:
        source = self.DECLARATION + (
            "    var received: [Int] = []\n"
            "    _ = try await client.bytes(for: 1, limit: 2) { _, _ in }\n"
            "    received = []\n")
        self.assertEqual([], captured_mutations(sendable_parameters(source), source))


if __name__ == "__main__":
    unittest.main()
