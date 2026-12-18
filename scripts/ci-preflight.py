#!/usr/bin/env python3
"""Fast, deterministic repository checks used by CI and the optional local hooks."""
from __future__ import annotations

import argparse
import functools
import json
import re
import subprocess
import sys
import struct
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CREDENTIAL_SUFFIXES = {".p12", ".pfx", ".key", ".mobileprovision", ".provisionprofile"}
TEXT_SUFFIXES = {
    ".swift", ".py", ".js", ".ts", ".sh", ".yml", ".yaml", ".xcconfig",
    ".plist", ".json", ".xml", ".h", ".c", ".m", ".mm", ".cpp", ".md",
    ".txt", ".pem", ".env", ".conf", ".ini", ".cfg", ".toml", ".properties",
}
SECRET_PATTERNS = [
    ("private-key PEM block", re.compile(rb"-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----")),
    ("OpenAI-style API key", re.compile(rb"\bsk-(?:proj-|live-|test-)?[A-Za-z0-9_-]{24,}\b")),
    ("Google API key", re.compile(rb"\bAIza[0-9A-Za-z_-]{30,}\b")),
    ("GitHub token", re.compile(rb"\bgh[pousr]_[A-Za-z0-9]{30,}\b")),
    ("Slack token", re.compile(rb"\bxox[baprs]-[A-Za-z0-9-]{20,}\b")),
    ("AWS access key", re.compile(rb"\bAKIA[0-9A-Z]{16}\b")),
    ("Telegram bot token", re.compile(rb"\b[0-9]{8,}:[A-Za-z0-9_-]{30,}\b")),
]


def tracked_paths(staged: bool) -> list[Path]:
    command = ["git", "diff", "--cached", "--name-only", "-z"] if staged else [
        "git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"
    ]
    raw = subprocess.check_output(command, cwd=ROOT)
    return [ROOT / item.decode("utf-8", "surrogateescape") for item in raw.split(b"\0") if item]


def security_check(paths: list[Path]) -> list[str]:
    issues: list[str] = []
    for path in paths:
        relative = path.relative_to(ROOT).as_posix()
        if relative.startswith(("KagiStoreCore/Tests/", "KagiStoreTests/")) or "Fixtures" in path.parts:
            continue
        if path.suffix.lower() in CREDENTIAL_SUFFIXES:
            ignored = subprocess.run(
                ["git", "check-ignore", "-q", "--", relative], cwd=ROOT, check=False
            ).returncode == 0
            if not ignored:
                issues.append(f"Unignored credential or signing identity file: {relative}")
            continue
        if not path.is_file() or (path.suffix.lower() not in TEXT_SUFFIXES and not path.name.startswith(".env")):
            continue
        try:
            data = path.read_bytes()
        except OSError:
            continue
        if b"\0" in data[:4096]:
            continue
        for label, pattern in SECRET_PATTERNS:
            if pattern.search(data):
                issues.append(f"Possible {label} in {relative}")
    return issues


def sendable_callback_check(report_paths: list[Path] | None = None) -> list[str]:
    """Reject bare closure variables passed to @MainActor @Sendable callbacks.

    Callback declarations are indexed across both Swift modules, while findings are limited
    to changed source files so untouched legacy call sites do not block unrelated work.
    """
    issues: list[str] = []
    target_roots = (ROOT / "KagiStore", ROOT / "KagiStoreCore")
    changed = set(report_paths) if report_paths is not None else None
    function_declaration = re.compile(r"\b(?:func\s+[A-Za-z_]\w*|init)\s*\(")
    callback_parameter = re.compile(
        r"(?:^|,)\s*(?:([A-Za-z_]\w*)\s+)?([A-Za-z_]\w*)\s*:\s*"
        r"(?:@escaping\s+)?\(*\s*(?:@MainActor\s+@Sendable|@Sendable\s+@MainActor)\b"
    )
    sources: list[tuple[Path, str]] = []
    callback_labels: set[str] = set()
    for root in target_roots:
        for path in sorted(root.rglob("*.swift")):
            try:
                source = path.read_text(encoding="utf-8")
            except OSError:
                continue
            code = swift_code_without_comments_or_strings(source)
            sources.append((path, code))
            for declaration in function_declaration.finditer(code):
                opening = declaration.end() - 1
                depth = 0
                for closing in range(opening, len(code)):
                    if code[closing] == "(":
                        depth += 1
                    elif code[closing] == ")":
                        depth -= 1
                        if depth == 0:
                            break
                else:
                    continue
                parameters = code[opening + 1:closing]
                for parameter in callback_parameter.finditer(parameters):
                    label = parameter.group(1) or parameter.group(2)
                    if label != "_":
                        callback_labels.add(label)

    for path, code in sources:
        if changed is not None and path not in changed:
            continue
        for label in callback_labels:
            argument = re.compile(
                rf"\b{re.escape(label)}\s*:\s*([A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*)*)\b"
            )
            for match in argument.finditer(code):
                expression = match.group(1)
                variable = expression.rsplit(".", 1)[-1].strip()
                sendable_declaration = re.compile(
                    rf"\b(?:let|var)\s+{re.escape(variable)}\s*:\s*[^=;]*@Sendable[^=;]*="
                    rf"|\b{re.escape(variable)}\s*:\s*(?:@escaping\s+)?"
                    rf"(?:@MainActor\s+@Sendable|@Sendable\s+@MainActor)\b"
                )
                if sendable_declaration.search(code[:match.start()]) is None:
                    line = code.count("\n", 0, match.start()) + 1
                    issues.append(
                        f"Swift 6 rule 2: bare non-@Sendable callback value '{expression}' passed for "
                        f"'{label}' in {path.relative_to(ROOT)}:{line}; explicitly type it @Sendable."
                    )
    return issues


def changed_swift_paths(staged: bool) -> list[Path]:
    """Return changed Swift files, including the last commit for pre-push runs."""
    commands: list[list[str]] = []
    if staged:
        commands.append(["git", "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR"])
    else:
        commands.append(["git", "diff", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"])
        try:
            subprocess.run(
                ["git", "rev-parse", "--verify", "HEAD^"],
                cwd=ROOT,
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            commands.append([
                "git", "diff", "HEAD^", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"
            ])
        except subprocess.CalledProcessError:
            pass
        commands.append(["git", "ls-files", "--others", "--exclude-standard", "-z"])

    paths: set[Path] = set()
    for command in commands:
        raw = subprocess.check_output(command, cwd=ROOT)
        for item in raw.split(b"\0"):
            if not item:
                continue
            relative = Path(item.decode("utf-8", "surrogateescape"))
            if relative.suffix.lower() != ".swift" or not relative.parts:
                continue
            if relative.parts[0] not in {"KagiStore", "KagiStoreCore"}:
                continue
            absolute = ROOT / relative
            if absolute.is_file():
                paths.add(absolute)
    return sorted(paths)


def autofix_swift_paths(staged: bool = False) -> list[Path]:
    """Collect changed Swift files across app, package, widget, share, and test targets."""
    commands: list[list[str]] = []
    if staged:
        commands.append(["git", "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR"])
    else:
        commands.append(["git", "diff", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"])
        try:
            subprocess.run(
                ["git", "rev-parse", "--verify", "HEAD^"], cwd=ROOT, check=True,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            commands.append(["git", "diff", "HEAD^", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"])
        except subprocess.CalledProcessError:
            pass
        commands.append(["git", "ls-files", "--others", "--exclude-standard", "-z"])
    paths: set[Path] = set()
    for command in commands:
        for item in subprocess.check_output(command, cwd=ROOT).split(b"\0"):
            if not item:
                continue
            relative = Path(item.decode("utf-8", "surrogateescape"))
            absolute = ROOT / relative
            if relative.suffix.lower() == ".swift" and absolute.is_file():
                paths.add(absolute)
    return sorted(paths)


def static_guard_swift_paths(staged: bool = False) -> list[Path]:
    """Use worktree changes locally, or the last commit after checkout in CI."""
    if staged:
        return autofix_swift_paths(staged=True)
    changed_raw = subprocess.check_output(
        ["git", "diff", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"], cwd=ROOT
    )
    untracked_raw = subprocess.check_output(
        ["git", "ls-files", "--others", "--exclude-standard", "-z"], cwd=ROOT
    )
    worktree_items = [item for item in (*changed_raw.split(b"\0"), *untracked_raw.split(b"\0")) if item]
    if worktree_items:
        paths: set[Path] = set()
        for item in worktree_items:
            relative = Path(item.decode("utf-8", "surrogateescape"))
            absolute = ROOT / relative
            if relative.suffix.lower() == ".swift" and absolute.is_file():
                paths.add(absolute)
        return sorted(paths)
    return autofix_swift_paths(staged=False)


def swift_code_without_comments_or_strings(source: str) -> str:
    """Mask Swift comments and string literals without changing offsets or newlines."""
    chars = list(source)
    length = len(source)
    index = 0

    def blank(start: int, end: int) -> None:
        for position in range(start, end):
            if chars[position] != "\n":
                chars[position] = " "

    while index < length:
        if source.startswith("//", index):
            end = source.find("\n", index)
            end = length if end < 0 else end
            blank(index, end)
            index = end
            continue
        if source.startswith("/*", index):
            start = index
            depth = 1
            index += 2
            while index < length and depth:
                if source.startswith("/*", index):
                    depth += 1
                    index += 2
                elif source.startswith("*/", index):
                    depth -= 1
                    index += 2
                else:
                    index += 1
            blank(start, index)
            continue

        quote_start = index
        hashes = 0
        while quote_start < length and source[quote_start] == "#":
            hashes += 1
            quote_start += 1
        if quote_start < length and source[quote_start] == '"':
            triple = source.startswith('"""', quote_start)
            delimiter = '"""' if triple else '"'
            start = index
            cursor = quote_start + len(delimiter)
            closing = delimiter + ("#" * hashes)
            while cursor < length:
                if source.startswith(closing, cursor):
                    cursor += len(closing)
                    break
                if source[cursor] == "\\":
                    if hashes:
                        escape_prefix = "\\" + ("#" * hashes)
                        if source.startswith(escape_prefix, cursor):
                            cursor += len(escape_prefix)
                            if cursor < length:
                                cursor += 1
                            continue
                    else:
                        cursor += 2
                        continue
                cursor += 1
            blank(start, min(cursor, length))
            index = min(cursor, length)
            continue
        index += 1
    return "".join(chars)


def swift_matching_brace(code: str, opening: int) -> int | None:
    if opening < 0 or opening >= len(code) or code[opening] != "{":
        return None
    depth = 0
    for index in range(opening, len(code)):
        if code[index] == "{":
            depth += 1
        elif code[index] == "}":
            depth -= 1
            if depth == 0:
                return index
    return None


def swift_matching_delimiter(code: str, opening: int, left: str = "(", right: str = ")") -> int | None:
    """Find a matching delimiter in comment/string-masked Swift without rewriting braces."""
    if opening < 0 or opening >= len(code) or code[opening] != left:
        return None
    depth = 0
    for index in range(opening, len(code)):
        if code[index] == left:
            depth += 1
        elif code[index] == right:
            depth -= 1
            if depth == 0:
                return index
    return None


def swift_top_level_arguments(code: str, opening: int, closing: int) -> list[tuple[int, int]]:
    """Return argument spans split on commas outside nested delimiters."""
    spans: list[tuple[int, int]] = []
    start = opening + 1
    stack: list[str] = []
    pairs = {"(": ")", "[": "]", "{": "}"}
    for index in range(opening + 1, closing):
        char = code[index]
        if char in pairs:
            stack.append(pairs[char])
        elif stack and char == stack[-1]:
            stack.pop()
        elif char == "," and not stack:
            spans.append((start, index))
            start = index + 1
    if start < closing or spans:
        spans.append((start, closing))
    return spans


def normalize_trailing_whitespace(source: str) -> str:
    """Trim line-end spaces and trailing blank lines, retaining one final newline."""
    lines = [line.rstrip("\r\n").rstrip(" \t") for line in source.splitlines()]
    while lines and not lines[-1]:
        lines.pop()
    return "\n".join(lines) + ("\n" if source or lines else "")


def _swift_import_insert(source: str, required: list[str]) -> str:
    if not required:
        return source
    import_matches = list(re.finditer(r"^\s*import\b", source, flags=re.MULTILINE))
    if import_matches and "#if" in source[:import_matches[-1].start()]:
        return source
    lines = source.splitlines(keepends=True)
    import_lines = [index for index, line in enumerate(lines) if re.match(r"^\s*import\b", line)]
    if import_lines:
        insert_at = import_lines[-1] + 1
    else:
        insert_at = 0
        while insert_at < len(lines) and (lines[insert_at].startswith("//") or not lines[insert_at].strip()):
            insert_at += 1
        if insert_at == 0 and lines and lines[0].startswith("#!"):
            insert_at = 1
    lines.insert(insert_at, "".join(f"import {module}\n" for module in required))
    return "".join(lines)


def _swift_try_is_handled(body: str) -> bool:
    """Return true when every throwing try is inside a do/catch or XCTest throws assertion."""
    ignored: list[tuple[int, int]] = []
    for match in re.finditer(r"\bdo\s*\{", body):
        opening = body.find("{", match.start(), match.end())
        closing = swift_matching_brace(body, opening)
        if closing is None:
            continue
        if re.match(r"\s*catch\b", body[closing + 1:]):
            ignored.append((opening + 1, closing))

    assertion = re.compile(r"\bXCTAssertThrows\w*\b")
    for match in assertion.finditer(body):
        cursor = match.end()
        while cursor < len(body) and body[cursor].isspace():
            cursor += 1
        if cursor < len(body) and body[cursor] == "(":
            closing = swift_matching_delimiter(body, cursor)
            if closing is not None:
                ignored.append((cursor + 1, closing))
                cursor = closing + 1
                while cursor < len(body) and body[cursor].isspace():
                    cursor += 1
        if cursor < len(body) and body[cursor] == "{":
            closing = swift_matching_brace(body, cursor)
            if closing is not None:
                ignored.append((cursor + 1, closing))

    throwing_tries = re.finditer(r"\btry\b\s+(?![?!])", body)
    return all(any(start <= match.start() < end for start, end in ignored) for match in throwing_tries)


def _add_throws_to_tests(source: str) -> str:
    code = swift_code_without_comments_or_strings(source)
    insertions: list[tuple[int, str]] = []
    for start, opening, closing, _, signature in swift_function_bodies(code):
        name = re.search(r"\bfunc\s+(test\w*)\b", signature)
        if name is None or re.search(r"\b(?:throws|rethrows)\b", signature):
            continue
        body = code[opening + 1:closing]
        if _swift_try_is_handled(body):
            continue
        if not re.search(r"\btry\b\s+(?![?!])", body):
            continue
        async_effect = re.search(r"\basync\b", signature)
        if async_effect:
            insertions.append((start + async_effect.end(), " throws"))
            continue
        parameter_open = code.find("(", start, opening)
        parameter_close = swift_matching_delimiter(code, parameter_open)
        if parameter_close is not None:
            insertions.append((parameter_close + 1, " throws"))
    for offset, text in reversed(insertions):
        source = source[:offset] + text + source[offset:]
    return source


def _normalize_unsafe_certificate_casts(source: str) -> str:
    code = swift_code_without_comments_or_strings(source)
    replacements: list[tuple[int, int]] = []
    for match in re.finditer(r"\bunsafeBitCast\s*\(", code):
        opening = code.find("(", match.start(), match.end())
        closing = swift_matching_delimiter(code, opening)
        if closing is None:
            continue
        arguments = swift_top_level_arguments(code, opening, closing)
        if len(arguments) != 2:
            continue
        target_start, target_end = arguments[1]
        target = code[target_start:target_end]
        if re.fullmatch(r"\s*to\s*:\s*SecCertificate\s*\.\s*self\s*", target):
            name = re.match(r"unsafeBitCast", code[match.start():])
            if name:
                replacements.append((match.start(), match.start() + name.end()))
    for start, end in reversed(replacements):
        source = source[:start] + "unsafeDowncast" + source[end:]
    return source


def _add_existential_any(source: str) -> str:
    code = swift_code_without_comments_or_strings(source)
    replacements: list[tuple[int, int, str]] = []
    property_pattern = re.compile(
        r"(?m)^(\s*(?:(?:@[A-Za-z_]\w*(?:\([^()\n]*\))?|"
        r"public|private|fileprivate|internal|package|static|class|final|lazy|weak|unowned|nonisolated|override|"
        r"(?:private|fileprivate)\s*\(\s*set\s*\))\s+)*"
        r"(?:var|let)\s+[A-Za-z_]\w*\s*:\s*)(Decoder|Encoder)(?![A-Za-z0-9_?.])"
    )
    for match in property_pattern.finditer(code):
        replacements.append((match.start(2), match.end(2), "any " + match.group(2)))

    for start, opening, _, _, _ in swift_function_bodies(code):
        parameter_open = code.find("(", start, opening)
        parameter_close = swift_matching_delimiter(code, parameter_open)
        if parameter_close is None:
            continue
        for match in re.finditer(r":\s*(Decoder|Encoder)(?![A-Za-z0-9_?.])", code[parameter_open + 1:parameter_close]):
            type_start = parameter_open + 1 + match.start(1)
            type_end = parameter_open + 1 + match.end(1)
            replacements.append((type_start, type_end, "any " + match.group(1)))

    for start, end, replacement in sorted(set(replacements), reverse=True):
        source = source[:start] + replacement + source[end:]
    return source


PACKAGE_TYPE_MODULES = {
    "KagiFoundation": "KagiStoreCore/Sources/KagiFoundation",
    "KagiStoreArchives": "KagiStoreCore/Sources/Archives",
    "KagiStoreMachO": "KagiStoreCore/Sources/MachO",
    "CoreSigner": "KagiStoreCore/Sources/Core",
    "Storage": "KagiStoreCore/Sources/Storage",
    "SigningModels": "KagiStoreCore/Sources/Native/Optimization/SigningModels.swift",
    "Signing": "KagiStoreCore/Sources/Native",
    "KagiStoreNetwork": "KagiStoreCore/Sources/Network",
}


@functools.lru_cache(maxsize=1)
def package_type_modules() -> dict[str, str]:
    """Index public package types so preflight can catch missing direct imports."""
    declarations: dict[str, set[str]] = {}
    declaration = re.compile(
        r"\bpublic\s+(?:(?:open|final|indirect|nonisolated)\s+)*"
        r"(?:class|struct|enum|protocol|actor|typealias)\s+([A-Za-z_]\w*)"
    )
    for module, relative_root in PACKAGE_TYPE_MODULES.items():
        root = ROOT / relative_root
        if root.is_file():
            paths = [root]
        elif root.is_dir():
            paths = sorted(root.rglob("*.swift"))
        else:
            continue
        for path in paths:
            if module == "Signing" and path == ROOT / PACKAGE_TYPE_MODULES["SigningModels"]:
                # SigningModels is a separately declared target excluded from Signing.
                continue
            try:
                code = swift_code_without_comments_or_strings(path.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError):
                continue
            for match in declaration.finditer(code):
                declarations.setdefault(match.group(1), set()).add(module)
    return {
        symbol: next(iter(modules))
        for symbol, modules in declarations.items()
        if len(modules) == 1
    }


def swift_imported_modules(code: str) -> set[str]:
    """Parse module names from normal, testable, and symbol-qualified imports."""
    pattern = re.compile(
        r"^[ \t]*(?:(?:@testable|@preconcurrency)[ \t]+)?import[ \t]+"
        r"(?:(?:class|enum|func|protocol|struct|typealias|var)[ \t]+)?([A-Za-z_]\w*)",
        re.MULTILINE,
    )
    return set(pattern.findall(code))


def missing_package_imports(relative_path: str, source: str) -> list[str]:
    """Return package modules needed by referenced public types but not imported."""
    code = swift_code_without_comments_or_strings(source)
    imported = swift_imported_modules(code)
    current_module = next(
        (module for module, root in PACKAGE_TYPE_MODULES.items()
         if relative_path == root or relative_path.startswith(root + "/")),
        None,
    )
    declared_locally = set(re.findall(
        r"\b(?:class|struct|enum|protocol|actor|typealias)\s+([A-Za-z_]\w*)", code
    ))
    required: set[str] = set()
    for symbol, module in package_type_modules().items():
        if module == current_module or module in imported or symbol in declared_locally:
            continue
        if symbol in {"Binding", "State"} and "SwiftUI" in imported:
            continue
        occurrences = re.finditer(rf"\b{re.escape(symbol)}\b", code)
        if any(match.start() == 0 or code[match.start() - 1] != "@" for match in occurrences):
            required.add(module)
    return sorted(required)


def check_package_imports(path: Path, source: str) -> list[str]:
    """Report missing first-party SwiftPM module imports before Xcode compilation."""
    relative = path.relative_to(ROOT).as_posix()
    missing = missing_package_imports(relative, source)
    if not missing:
        return []
    modules = ", ".join(missing)
    return [
        f"Missing direct Swift package import(s) in {relative}: {modules}; "
        "add the imports before building."
    ]


def fix_swift_source(relative_path: str, source: str) -> str:
    """Apply conservative, idempotent Swift 6 fixes without changing brace structure."""
    code = swift_code_without_comments_or_strings(source)
    imports = swift_imported_modules(code)
    foundation_symbols = re.compile(
        r"\b(?:URL|URLComponents|URLRequest|URLSession|URLCache|Data|Date|UUID|FileManager|"
        r"UserDefaults|ProcessInfo|Bundle|JSONEncoder|JSONDecoder|JSONSerialization|"
        r"ISO8601DateFormatter|Calendar|TimeZone|Locale|NotificationCenter|Notification|"
        r"NSError|NSNumber|NSObject|NSLock|NSCache|CharacterSet|NSRegularExpression|FileHandle|RunLoop|Timer|"
        r"DateFormatter|URLQueryItem|OperationQueue|DispatchTime|DispatchQueue)\b"
    )
    swiftui_symbols = re.compile(
        r"@(?:State|StateObject|Binding|ObservedObject|Environment|EnvironmentObject|AppStorage|"
        r"SceneStorage|FocusState|GestureState)\b|"
        r"\b(?:View|Color|VStack|HStack|ZStack|Text|TextField|Button|Image|Label|Spacer|Group|"
        r"ForEach|ScrollView|NavigationStack|NavigationSplitView|NavigationLink|ToolbarItem|"
        r"GeometryReader|Form|Section|List|Toggle|Slider|Picker|ProgressView|AnyView|"
        r"Font|Menu|TabView|DisclosureGroup|LazyVGrid|LazyVStack|ViewThatFits|Canvas|Shape|"
        r"RoundedRectangle|Circle|Link|ShareLink|ControlGroup)\b"
    )
    required: list[str] = []
    if "SwiftUI" not in imports and swiftui_symbols.search(code):
        required.append("SwiftUI")
    if "Foundation" not in imports and foundation_symbols.search(code):
        required.append("Foundation")
    for module in missing_package_imports(relative_path, code):
        if module not in imports and module not in required:
            required.append(module)
    source = _swift_import_insert(source, required)
    source = _add_throws_to_tests(source)
    source = _normalize_unsafe_certificate_casts(source)
    source = _add_existential_any(source)
    return normalize_trailing_whitespace(source)


def check_section_initializer_source(path: Path, source: str) -> list[str]:
    code = swift_code_without_comments_or_strings(source)
    issues: list[str] = []
    for match in re.finditer(r"\bSection\s*\(", code):
        opening = code.find("(", match.start(), match.end())
        closing = swift_matching_delimiter(code, opening)
        if closing is None:
            continue
        arguments = swift_top_level_arguments(code, opening, closing)
        if not arguments:
            continue
        first_start, first_end = arguments[0]
        first_argument = source[first_start:first_end].strip()
        if re.match(r"[A-Za-z_]\w*\s*:", first_argument):
            continue
        tail = closing + 1
        while tail < len(code) and code[tail].isspace():
            tail += 1
        if tail >= len(code) or code[tail] != "{":
            continue
        if re.search(r"\bheader\s*:", code[opening + 1:closing]):
            continue
        issues.append(
            f"SwiftUI Section shorthand in {path.as_posix()}:{swift_line_number(code, match.start())}; "
            "use Section { ... } header: { Text(\"...\") }."
        )
    return issues


def check_spotlight_callback_source(path: Path, source: str) -> list[str]:
    code = swift_code_without_comments_or_strings(source)
    functions = swift_function_bodies(code)
    issues: list[str] = []
    calls = re.compile(r"\b(indexSearchableItems|deleteSearchableItems)\s*\(")
    for match in calls.finditer(code):
        opening = code.find("(", match.start(), match.end())
        closing = swift_matching_delimiter(code, opening)
        if closing is None:
            continue
        arguments = code[opening + 1:closing]
        callback_open: int | None = None
        named_handler = re.search(r"\bcompletionHandler\s*:\s*", arguments)
        if named_handler:
            callback_open = code.find("{", opening + 1 + named_handler.end(), closing)
        else:
            cursor = closing + 1
            while cursor < len(code) and code[cursor].isspace():
                cursor += 1
            if cursor < len(code) and code[cursor] == "{":
                callback_open = cursor
        if callback_open is None or callback_open < 0:
            continue

        annotated_callback = "@Sendable" in code[callback_open:min(len(code), callback_open + 160)]
        nonisolated_function = False
        for function_start, function_open, function_close, _, signature in functions:
            if not (function_open < match.start() < function_close):
                continue
            line_start = code.rfind("\n", 0, function_start) + 1
            modifier_prefix = code[line_start:function_start]
            nonisolated_function = bool(
                re.search(r"\bnonisolated\b", signature)
                or re.search(r"\bnonisolated\b", modifier_prefix)
            )
            break
        if not annotated_callback and not nonisolated_function:
            issues.append(
                f"CoreSpotlight completion callback in {path.as_posix()}:{swift_line_number(code, match.start())} "
                "must be inside a nonisolated helper or explicitly @Sendable callback."
            )
    return issues


def _swift_nonvoid_return(signature: str) -> bool:
    parentheses = 0
    brackets = 0
    arrows: list[int] = []
    index = 0
    while index < len(signature) - 1:
        char = signature[index]
        if char == "(":
            parentheses += 1
        elif char == ")":
            parentheses = max(0, parentheses - 1)
        elif char == "[":
            brackets += 1
        elif char == "]":
            brackets = max(0, brackets - 1)
        elif signature.startswith("->", index) and parentheses == 0 and brackets == 0:
            arrows.append(index)
            index += 1
        index += 1
    if not arrows:
        return False
    return_type = signature[arrows[-1] + 2:].strip()
    return re.fullmatch(r"(?:Void|\(\s*\))", return_type) is None


def check_bare_switch_return_source(path: Path, source: str) -> list[str]:
    code = swift_code_without_comments_or_strings(source)
    issues: list[str] = []
    for start, opening, closing, _, signature in swift_function_bodies(code):
        if not _swift_nonvoid_return(signature):
            continue
        body = code[opening + 1:closing]
        for match in re.finditer(r"\bswitch\b", body):
            switch_open = body.find("{", match.end())
            if switch_open < 0:
                continue
            switch_close = swift_matching_brace(body, switch_open)
            if switch_close is None or body[switch_close + 1:].strip():
                continue
            prefix = body[:match.start()]
            # Only inspect a top-level final switch, and only when another statement precedes it.
            if prefix.count("{") != prefix.count("}") or not prefix.strip():
                continue
            if re.search(r"\breturn\s*$", prefix):
                continue
            issues.append(
                f"Non-Void function ending in a bare switch in {path.as_posix()}:"
                f"{swift_line_number(code, opening + 1 + match.start())}; add an explicit return."
            )
            break
    return issues


def check_swift_static_guards(paths: list[Path]) -> list[str]:
    """Read-only checks for package imports and common Swift compiler hazards."""
    issues: list[str] = []
    for path in paths:
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        relative = path.relative_to(ROOT)
        issues.extend(check_package_imports(path, source))
        issues.extend(check_section_initializer_source(relative, source))
        issues.extend(check_spotlight_callback_source(relative, source))
        issues.extend(check_bare_switch_return_source(relative, source))
    return issues


def check_repository_section_headers() -> list[str]:
    """Enforce explicit Section content/header builders across the entire app source tree."""
    issues: list[str] = []
    source_root = ROOT / "KagiStore"
    for path in sorted(source_root.rglob("*.swift")):
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        issues.extend(check_section_initializer_source(path.relative_to(ROOT), source))
    return issues


def swift_view_property_complexity_warnings() -> list[str]:
    """Warn when SwiftUI bodies or result-builder view properties grow too large."""
    declaration = re.compile(
        r"(?P<attributes>(?:@[A-Za-z_]\w*(?:\([^()\n]*\))?\s*)*)"
        r"(?:(?:public|private|fileprivate|internal|package|static|final|nonisolated|override|lazy)\s+)*"
        r"var\s+(?P<name>[A-Za-z_]\w*)\s*:\s*(?:some\s+)?View\b[^{};]*\{"
    )
    warnings: list[str] = []
    for root_name in ("KagiStore", "KagiStoreCore"):
        root = ROOT / root_name
        if not root.is_dir():
            continue
        for path in sorted(root.rglob("*.swift")):
            try:
                source = path.read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            code = swift_code_without_comments_or_strings(source)
            for match in declaration.finditer(code):
                if match.group("name") != "body" and "@ViewBuilder" not in match.group("attributes"):
                    continue
                opening = match.end() - 1
                closing = swift_matching_brace(code, opening)
                if closing is None:
                    continue
                line_count = swift_line_number(code, closing) - swift_line_number(code, opening) + 1
                if line_count > 120:
                    warnings.append(
                        f"{path.relative_to(ROOT)}:{swift_line_number(code, match.start())}: "
                        f"SwiftUI property '{match.group('name')}' spans {line_count} lines (>120); "
                        "split it into focused @ViewBuilder subviews (aim for <=60 lines)."
                    )
    return warnings


def swift_function_bodies(code: str) -> list[tuple[int, int, int, bool, str]]:
    """Find function bodies and report whether their declaration is async."""
    declarations = re.compile(r"\b(?:func\s+[A-Za-z_]\w*|init|deinit)\b")
    bodies: list[tuple[int, int, int, bool, str]] = []
    for match in declarations.finditer(code):
        cursor = match.end()
        parentheses = 0
        brackets = 0
        opening: int | None = None
        while cursor < len(code):
            char = code[cursor]
            if char == "(":
                parentheses += 1
            elif char == ")":
                parentheses = max(0, parentheses - 1)
            elif char == "[":
                brackets += 1
            elif char == "]":
                brackets = max(0, brackets - 1)
            elif char == "{" and parentheses == 0 and brackets == 0:
                opening = cursor
                break
            elif char == ";" and parentheses == 0 and brackets == 0:
                break
            cursor += 1
        if opening is None:
            continue
        closing = swift_matching_brace(code, opening)
        if closing is None:
            continue
        signature = code[match.start():opening]
        bodies.append((match.start(), opening, closing, bool(re.search(r"\basync\b", signature)), signature))
    return bodies


def swift_braced_calls(code: str, call_pattern: str) -> list[tuple[int, int, int]]:
    calls: list[tuple[int, int, int]] = []
    for match in re.finditer(call_pattern, code):
        opening = code.find("{", match.end(), min(len(code), match.end() + 400))
        if opening < 0:
            continue
        closing = swift_matching_brace(code, opening)
        if closing is not None:
            calls.append((match.start(), opening, closing))
    return calls


def swift_line_number(code: str, offset: int) -> int:
    return code.count("\n", 0, offset) + 1


def swift_type_scopes(code: str) -> list[tuple[int, int, str, str, bool]]:
    """Return (open, close, kind, name, main-actor-isolated) type scopes."""
    scopes: list[tuple[int, int, str, str, bool]] = []
    declaration = re.compile(r"\b(actor|class|struct|enum|extension)\s+([A-Za-z_]\w*)")
    for match in declaration.finditer(code):
        opening = code.find("{", match.end())
        if opening < 0:
            continue
        closing = swift_matching_brace(code, opening)
        if closing is None:
            continue
        previous_boundary = max(code.rfind("}", 0, match.start()), code.rfind(";", 0, match.start()))
        header_prefix = code[previous_boundary + 1:match.start()]
        header_end = code.find("{", match.end())
        header = code[match.start():header_end]
        is_main_actor = match.group(1) == "actor" or "@MainActor" in header_prefix
        scopes.append((opening, closing, match.group(1), match.group(2), is_main_actor))
    return scopes


def _swift_top_level_split(source: str, delimiter: str) -> list[str]:
    """Split Swift text on a delimiter while ignoring nested delimiters."""
    pieces: list[str] = []
    stack: list[str] = []
    pairs = {"(": ")", "[": "]", "{": "}"}
    start = 0
    for index, char in enumerate(source):
        if char in pairs:
            stack.append(pairs[char])
        elif stack and char == stack[-1]:
            stack.pop()
        elif char == delimiter and not stack:
            pieces.append(source[start:index])
            start = index + 1
    pieces.append(source[start:])
    return pieces


def _swift_parameter_signature(code: str, opening: int, closing: int) -> tuple[tuple[str, str], ...]:
    parameters: list[tuple[str, str]] = []
    for start, end in swift_top_level_arguments(code, opening, closing):
        argument = code[start:end].strip()
        parts = _swift_top_level_split(argument, ":")
        if len(parts) == 1:
            parameters.append(("", re.sub(r"\s+", "", argument)))
            continue
        labels = re.findall(r"`([^`]+)`|\b([A-Za-z_]\w*)\b|(?<!\w)_\b", parts[0])
        label = next((quoted or word or "_" for quoted, word in labels), "")
        type_text = _swift_top_level_split(":".join(parts[1:]), "=")[0]
        parameters.append((label, re.sub(r"\s+", "", type_text)))
    return tuple(parameters)


def _swift_member_signatures(code: str, match: re.Match[str]) -> list[tuple[object, ...]]:
    kind = match.group(1)
    if kind in {"var", "let"}:
        line_end = code.find("\n", match.end())
        if line_end < 0:
            line_end = len(code)
        tail = code[match.end():line_end]
        # Computed properties and closure initializers start a brace body. Keep only
        # the declaration head, but preserve names in comma-separated declarations.
        head_chars: list[str] = []
        stack: list[str] = []
        pairs = {"(": ")", "[": "]"}
        for char in tail:
            if char in pairs:
                stack.append(pairs[char])
            elif stack and char == stack[-1]:
                stack.pop()
            elif char == "{" and not stack:
                break
            head_chars.append(char)
        names: list[str] = []
        for declarator in _swift_top_level_split("".join(head_chars), ","):
            name_match = re.match(r"\s*(?:`([^`]+)`|([A-Za-z_]\w*))", declarator)
            if name_match:
                names.append(name_match.group(1) or name_match.group(2))
        if not names:
            return []
        prefix_start = max(code.rfind("\n", 0, match.start()), code.rfind("{", 0, match.start())) + 1
        is_static = bool(re.search(r"\b(?:static|class)\s+", code[prefix_start:match.start()]))
        return [("property", is_static, name) for name in names]

    cursor = match.end()
    name = "init"
    failable = ""
    if kind == "func":
        remainder = code[cursor:]
        name_match = re.match(r"\s*(`[^`]+`|[A-Za-z_]\w*|[^\s(<]+)", remainder)
        if name_match is None:
            return []
        name = name_match.group(1).strip("`")
        cursor += name_match.end()
        generic_open = code.find("<", cursor)
        opening = code.find("(", cursor)
        if opening < 0:
            return []
        if generic_open >= 0 and generic_open < opening:
            generic_close = code.find(">", generic_open, opening)
            if generic_close >= 0:
                cursor = generic_close + 1
                opening = code.find("(", cursor)
    else:
        while cursor < len(code) and code[cursor].isspace():
            cursor += 1
        if cursor < len(code) and code[cursor] in "?!":
            failable = code[cursor]
            cursor += 1
        opening = code.find("(", cursor)
        if opening < 0:
            return []

    closing = swift_matching_delimiter(code, opening)
    if closing is None:
        return []
    parameters = _swift_parameter_signature(code, opening, closing)
    tail_end = code.find("{", closing + 1)
    if tail_end < 0:
        tail_end = code.find("\n", closing + 1)
    if tail_end < 0:
        tail_end = len(code)
    tail = code[closing + 1:tail_end]
    effects = tuple(re.findall(r"\b(?:async|throws|rethrows)\b", tail))
    return_match = re.search(r"->\s*(.+)", tail, re.DOTALL)
    return_type = re.sub(r"\s+", "", return_match.group(1)) if return_match else ""
    prefix_start = max(code.rfind("\n", 0, match.start()), code.rfind("{", 0, match.start())) + 1
    is_static = bool(re.search(r"\b(?:static|class)\s+", code[prefix_start:match.start()]))
    return [(kind, is_static, name, failable, parameters, effects, return_type)]


def duplicate_swift_declaration_issues(path: Path, source: str) -> list[str]:
    """Find duplicate member signatures declared directly in one Swift type/extension scope."""
    code = swift_code_without_comments_or_strings(source)
    scopes = swift_type_scopes(code)
    if not scopes:
        return []
    brace_depth = [0] * len(code)
    depth = 0
    for index, char in enumerate(code):
        brace_depth[index] = depth
        if char == "{":
            depth += 1
        elif char == "}":
            depth = max(0, depth - 1)

    declarations = re.compile(r"\b(func|init|var|let)\b")
    seen: dict[tuple[int, tuple[object, ...]], tuple[int, str]] = {}
    issues: list[str] = []
    for opening, closing, _scope_kind, scope_name, _main_actor in scopes:
        member_depth = brace_depth[opening] + 1
        for match in declarations.finditer(code, opening + 1, closing):
            if brace_depth[match.start()] != member_depth:
                continue
            signatures = _swift_member_signatures(code, match)
            if not signatures:
                continue
            line = swift_line_number(code, match.start())
            for signature in signatures:
                key = (opening, signature)
                previous = seen.get(key)
                if previous is None:
                    seen[key] = (line, scope_name)
                    continue
                first_line, _ = previous
                relative = path.relative_to(ROOT).as_posix() if path.is_absolute() and path.is_relative_to(ROOT) else path.as_posix()
                issues.append(
                    f"Duplicate Swift member declaration in type/extension '{scope_name}' at "
                    f"{relative}:{line} (first declared at line {first_line})."
                )
    return issues


def check_repository_duplicate_swift_declarations() -> list[str]:
    roots = ("KagiStoreCore/Sources", "KagiStoreCore/Tests", "KagiStore", "KagiStoreTests")
    paths = sorted(path for root in roots for path in (ROOT / root).rglob("*.swift"))
    issues: list[str] = []
    for path in paths:
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError) as error:
            issues.append(f"Could not read Swift file {path.relative_to(ROOT)}: {error}")
            continue
        issues.extend(duplicate_swift_declaration_issues(path, source))
    return issues


def check_pasteboard_detection_callbacks() -> list[str]:
    """Require UIKit pasteboard detection to use the isolated Sendable callback bridge."""
    issues: list[str] = []
    call_pattern = re.compile(r"\bdetectPatterns\s*\(")
    for path in tracked_paths(False):
        if path.suffix.lower() != ".swift":
            continue
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        code = swift_code_without_comments_or_strings(source)
        functions = swift_function_bodies(code)
        type_scopes = swift_type_scopes(code)
        has_safe_callback_factory = False
        for function in functions:
            name_match = re.search(r"\bfunc\s+([A-Za-z_]\w*)", function[4])
            declaration_line = code[code.rfind("\n", 0, function[0]) + 1:function[0]]
            owner_types = [scope for scope in type_scopes if scope[0] < function[0] < scope[1]]
            if (
                name_match is not None
                and name_match.group(1) == "make"
                and re.search(r"\bstatic\s*$", declaration_line)
                and "@Sendable" in function[4]
                and any(scope[3] == "ClipboardPatternCompletion" and not scope[4] for scope in owner_types)
            ):
                has_safe_callback_factory = True
        for match in call_pattern.finditer(code):
            enclosing = [function for function in functions if function[1] < match.start() < function[2]]
            enclosing.sort(key=lambda function: function[2] - function[1])
            signature = enclosing[0][4] if enclosing else ""
            name_match = re.search(r"\bfunc\s+([A-Za-z_]\w*)", signature)
            helper_body = code[enclosing[0][1] + 1:enclosing[0][2]] if enclosing else ""
            routed_through_helper = (
                name_match is not None
                and name_match.group(1) == "detectProbableWebURL"
                and "ClipboardPatternCompletion.make" in helper_body
                and has_safe_callback_factory
            )
            if not routed_through_helper:
                issues.append(
                    f"UIKit pasteboard detection callback in {path.relative_to(ROOT)}:"
                    f"{swift_line_number(code, match.start())} must be routed through "
                    "ClipboardPatternDetector.detectProbableWebURL and its nonisolated @Sendable callback."
                )
    return issues


def check_swift6_concurrency_guards(staged: bool = False) -> list[str]:
    """Run the ten focused Swift 6/ExistentialAny guards on changed Swift sources.

    Scope-limited inspection avoids retroactively linting untouched legacy code. The existing
    Sendable callback guard remains repository-wide because its narrow syntax check is stable.
    """
    issues: list[str] = []
    paths = changed_swift_paths(staged)
    sources: dict[Path, tuple[str, str]] = {}
    for path in paths:
        try:
            raw = path.read_text(encoding="utf-8")
        except OSError:
            continue
        sources[path] = (raw, swift_code_without_comments_or_strings(raw))

    # Collect SwiftData model names for the Task.detached capture check.
    all_model_types: set[str] = set()
    for base in (ROOT / "KagiStore", ROOT / "KagiStoreCore"):
        for swift_path in base.rglob("*.swift"):
            try:
                code = swift_code_without_comments_or_strings(swift_path.read_text(encoding="utf-8"))
            except OSError:
                continue
            all_model_types.update(re.findall(r"@Model\s+(?:(?:final|public|internal|private)\s+)*class\s+([A-Za-z_]\w*)", code))

    # Rule 2: index declarations repository-wide, but report only changed files.
    issues.extend(sendable_callback_check(paths))

    for path, (_, code) in sources.items():
        relative = path.relative_to(ROOT).as_posix()
        functions = swift_function_bodies(code)

        # Rule 1: Foundation enumerators are non-Sendable and their iterator cannot be advanced
        # from async contexts. Keep enumeration inside an ordinary synchronous helper.
        for start, opening, closing, is_async, _ in functions:
            if not is_async:
                continue
            body = code[opening + 1:closing]
            direct_enumerator = re.search(
                r"\.\s*enumerator\s*\(|\bDirectoryEnumerator\b",
                body,
            )
            enumerator_names = {
                match.group(1)
                for match in re.finditer(
                    r"\b(?:let|var)\s+([A-Za-z_]\w*)\s*=\s*[^\n;]*\.\s*enumerator\s*\(",
                    body,
                )
            }
            loop_over_enumerator = any(
                re.search(rf"\bfor\b[^{{}};]{{0,240}}\bin\s+{re.escape(name)}\b", body)
                for name in enumerator_names
            )
            if direct_enumerator or loop_over_enumerator:
                issues.append(
                    f"Swift 6 rule 1: DirectoryEnumerator used in async function "
                    f"{relative}:{swift_line_number(code, start)}; move iteration into a synchronous helper."
                )

        # Rule 3: XCTest teardown closures must capture Sendable snapshots, not mutable Foundation services.
        service_declaration = re.compile(
            r"\b(?:let|var)\s+([A-Za-z_]\w*)\s*(?::\s*(?:UserDefaults|FileManager))?\s*=\s*"
            r"(?:UserDefaults\s*\.\s*standard|FileManager\s*\.\s*default|UserDefaults\s*\(|FileManager\s*\()"
        )
        for call_start, opening, closing in swift_braced_calls(code, r"\baddTeardownBlock\b"):
            body = code[opening + 1:closing]
            owner = [scope for scope in functions if scope[1] < call_start < scope[2]]
            scope_start = min(owner, key=lambda scope: scope[2] - scope[1])[1] if owner else 0
            service_variables = {
                match.group(1)
                for match in service_declaration.finditer(code[scope_start:call_start])
            }
            captured = [name for name in service_variables if re.search(rf"\b{re.escape(name)}\b", body)]
            if captured:
                issues.append(
                    f"Swift 6 rule 3: addTeardownBlock captures non-Sendable service variable(s) "
                    f"{', '.join(sorted(captured))} in {relative}:{swift_line_number(code, call_start)}; "
                    "capture Sendable values such as strings or URLs instead."
                )

        # Rule 4: the two CSSearchableIndex completion-handler overloads are unsafe on MainActor.
        type_scopes = swift_type_scopes(code)
        searchable_call = re.compile(
            r"CSSearchableIndex\s*\.\s*default\s*\(\s*\)\s*\.\s*"
            r"(indexSearchableItems|deleteSearchableItems)\s*\("
        )
        for match in searchable_call.finditer(code):
            actor_context = any(
                scope[0] < match.start() < scope[1] and scope[4]
                for scope in type_scopes
            )
            for function_start, function_open, function_close, _, _ in functions:
                if function_open < match.start() < function_close:
                    containing_type = [
                        scope for scope in type_scopes
                        if scope[0] < function_start < scope[1]
                    ]
                    actor_context = actor_context or any(scope[4] for scope in containing_type)
                    boundary = max(
                        code.rfind("}", 0, function_start),
                        code.rfind(";", 0, function_start),
                        code.rfind("\n\n", 0, function_start),
                    )
                    actor_context = actor_context or "@MainActor" in code[boundary + 1:function_start]
                    break
            if not actor_context:
                continue
            opening = match.end() - 1
            depth = 0
            closing = opening
            for closing in range(opening, len(code)):
                if code[closing] == "(":
                    depth += 1
                elif code[closing] == ")":
                    depth -= 1
                    if depth == 0:
                        break
            arguments = code[opening + 1:closing]
            if re.search(r"\bcompletionHandler\s*:", arguments):
                issues.append(
                    f"Swift 6 rule 4: CSSearchableIndex {match.group(1)} uses a completion handler "
                    f"in {relative}:{swift_line_number(code, match.start())}; use its async overload."
                )

        # Rule 5: blocking lock operations cannot suspend safely in an async function.
        for start, opening, closing, is_async, _ in functions:
            if not is_async:
                continue
            body = code[opening + 1:closing]
            if re.search(r"\b[A-Za-z_]\w*\s*\.\s*(?:lock|unlock)\s*\(\s*\)|\bos_unfair_lock_(?:lock|unlock)\s*\(", body):
                issues.append(
                    f"Swift 6 rule 5: synchronous lock operation in async function "
                    f"{relative}:{swift_line_number(code, start)}; use an actor or async-safe primitive."
                )

        # Rule 6: top-level mutable globals require explicit actor isolation or an unsafe opt-out.
        depth = 0
        pending_main_actor = False
        for line_number, line in enumerate(code.splitlines(), 1):
            line_start_depth = depth
            stripped = line.strip()
            if line_start_depth == 0:
                if "@MainActor" in stripped and not re.search(r"\b(?:class|struct|enum|func|var|let)\b", stripped):
                    pending_main_actor = True
                if re.match(r"^(?:(?:public|private|fileprivate|internal|package|lazy|static)\s+)*var\s+[A-Za-z_]\w*\b", stripped):
                    if "@MainActor" not in stripped and "nonisolated(unsafe)" not in stripped and not pending_main_actor:
                        issues.append(
                            f"Swift 6 rule 6: unisolated top-level mutable var in {relative}:{line_number}."
                        )
                    pending_main_actor = False
                elif stripped and not stripped.startswith("@"):
                    pending_main_actor = False
            depth += line.count("{") - line.count("}")
            depth = max(0, depth)

        # Rule 7: detached tasks may carry only Sendable snapshots, not SwiftData @Model values.
        model_declarations: dict[str, int] = {}
        for model_type in all_model_types:
            declaration_patterns = (
                rf"\b(?:let|var)\s+([A-Za-z_]\w*)\s*:\s*(?:any\s+)?{re.escape(model_type)}\b",
                rf"\b(?:let|var)\s+([A-Za-z_]\w*)\s*=\s*{re.escape(model_type)}\s*\(",
            )
            for pattern in declaration_patterns:
                for match in re.finditer(pattern, code):
                    model_declarations[match.group(1)] = match.start()
        detached_calls = swift_braced_calls(code, r"\bTask\s*\.\s*detached\b")
        for variable, declaration_offset in model_declarations.items():
            for _, opening, closing in detached_calls:
                body = code[opening + 1:closing]
                if re.search(rf"\b{re.escape(variable)}\b", body):
                    issues.append(
                        f"Swift 6 rule 7: detached task captures @Model value '{variable}' "
                        f"in {relative}:{swift_line_number(code, declaration_offset)}; capture a Sendable snapshot or PersistentIdentifier."
                    )
                    break

        # Rule 8 and rule 10 share type-scope information.
        type_scopes = swift_type_scopes(code)
        for opening, closing, kind, name, is_main_actor in type_scopes:
            if not is_main_actor:
                continue
            header_start = max(code.rfind("}", 0, opening), code.rfind(";", 0, opening)) + 1
            header = code[header_start:opening]
            if re.search(r"\b(?:Equatable|Hashable)\b", header):
                body = code[opening + 1:closing]
                for requirement, pattern in (
                    ("Equatable", r"\bstatic\s+func\s+==\s*\("),
                    ("Hashable", r"\bfunc\s+hash\s*\(\s*into\b[^)]*:")
                ):
                    if requirement not in header and not (requirement == "Equatable" and "Hashable" in header):
                        continue
                    for method in re.finditer(pattern, body):
                        declaration_line = body[body.rfind("\n", 0, method.start()) + 1:method.start()]
                        if "nonisolated" not in declaration_line:
                            issues.append(
                                f"Swift 6 rule 8: @MainActor {name} {requirement} witness needs nonisolated "
                                f"in {relative}:{swift_line_number(code, opening + 1 + method.start())}."
                            )

        # Rule 9: Swift 6 ExistentialAny requires explicit 'any' for Decoder and Encoder.
        for match in re.finditer(
            r"\b(?:init\s*\(\s*from\s+[A-Za-z_]\w*\s*:|func\s+encode\s*\(\s*to\s+[A-Za-z_]\w*\s*:)\s*"
            r"(?:Swift\s*\.\s*)?(Decoder|Encoder)\b",
            code,
        ):
            before = code[max(0, match.start() - 16):match.start()]
            if not re.search(r"\bany\s+$", before):
                issues.append(
                    f"Swift 6 rule 9: bare {match.group(1)} existential in {relative}:"
                    f"{swift_line_number(code, match.start())}; spell it 'any {match.group(1)}'."
                )

        # Rule 10: mutable static properties on non-actor types need explicit isolation.
        for match in re.finditer(r"\bstatic\s+var\s+([A-Za-z_]\w*)", code):
            line_end = code.find("\n", match.start())
            declaration_line = code[match.start():line_end if line_end >= 0 else len(code)]
            if "{" in declaration_line and "=" not in declaration_line:
                continue
            if line_end >= 0 and "=" not in declaration_line:
                following = code[line_end + 1:]
                next_line = next((line.strip() for line in following.splitlines() if line.strip()), "")
                if next_line.startswith("{"):
                    continue
            containing = [scope for scope in type_scopes if scope[0] < match.start() < scope[1]]
            containing.sort(key=lambda scope: scope[1] - scope[0])
            isolated_type = bool(containing and (containing[0][2] == "actor" or containing[0][4]))
            line_start = code.rfind("\n", 0, match.start()) + 1
            previous_start = code.rfind("\n", 0, max(0, line_start - 1)) + 1
            property_prefix = code[previous_start:match.start()]
            if not isolated_type and "@MainActor" not in property_prefix and "nonisolated(unsafe)" not in property_prefix:
                issues.append(
                    f"Swift 6 rule 10: mutable static var '{match.group(1)}' lacks isolation "
                    f"in {relative}:{swift_line_number(code, match.start())}."
                )

    return issues


def changed_text_paths(staged: bool = False) -> list[Path]:
    """Find changed text files for deterministic, scope-limited hygiene fixes."""
    commands: list[list[str]] = []
    if staged:
        commands.append(["git", "diff", "--cached", "--name-only", "-z", "--diff-filter=ACMR"])
    else:
        commands.append(["git", "diff", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"])
        try:
            subprocess.run(
                ["git", "rev-parse", "--verify", "HEAD^"], cwd=ROOT, check=True,
                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )
            commands.append(["git", "diff", "HEAD^", "HEAD", "--name-only", "-z", "--diff-filter=ACMR"])
        except subprocess.CalledProcessError:
            pass
        commands.append(["git", "ls-files", "--others", "--exclude-standard", "-z"])

    paths: set[Path] = set()
    for command in commands:
        for item in subprocess.check_output(command, cwd=ROOT).split(b"\0"):
            if not item:
                continue
            relative = Path(item.decode("utf-8", "surrogateescape"))
            absolute = ROOT / relative
            if relative.suffix.lower() in TEXT_SUFFIXES and absolute.is_file():
                paths.add(absolute)
    return sorted(paths)


def apply_swift_preflight_fixes(staged: bool = False) -> list[str]:
    """Apply safe, idempotent source fixes; no rewrite changes Swift brace structure."""
    changed: set[str] = set()
    for path in autofix_swift_paths(staged):
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        updated = fix_swift_source(path.relative_to(ROOT).as_posix(), source)
        if updated != source:
            path.write_text(updated, encoding="utf-8", newline="\n")
            changed.add(path.relative_to(ROOT).as_posix())

    if not staged:
        for path in changed_text_paths(staged=False):
            try:
                source = path.read_text(encoding="utf-8")
            except (OSError, UnicodeDecodeError):
                continue
            updated = normalize_trailing_whitespace(source)
            if updated != source:
                path.write_text(updated, encoding="utf-8", newline="\n")
                changed.add(path.relative_to(ROOT).as_posix())
    return sorted(changed)


def check_cross_file_symbol_guards(staged: bool = False) -> list[str]:
    """Catch changed cross-file writes to private(set) members and stale enum cases."""
    roots = (ROOT / "KagiStore", ROOT / "KagiStoreCore")
    changed = set(changed_swift_paths(staged))
    if not changed:
        return []

    sources: dict[Path, str] = {}
    for root in roots:
        for path in root.rglob("*.swift"):
            try:
                sources[path] = swift_code_without_comments_or_strings(path.read_text(encoding="utf-8"))
            except (OSError, UnicodeDecodeError):
                continue

    issues: list[str] = []
    setters: dict[str, set[tuple[Path, str | None]]] = {}
    setter_declaration = re.compile(r"\bprivate\s*\(\s*set\s*\)\s*var\s+([A-Za-z_]\w*)\b")
    type_scopes_by_path = {path: swift_type_scopes(code) for path, code in sources.items()}
    for path, code in sources.items():
        for match in setter_declaration.finditer(code):
            containing = [scope for scope in type_scopes_by_path[path] if scope[0] < match.start() < scope[1]]
            containing.sort(key=lambda scope: scope[1] - scope[0])
            owner_type = containing[0][3] if containing else None
            setters.setdefault(match.group(1), set()).add((path, owner_type))

    setter_paths_that_changed = {
        owner_path
        for owners in setters.values()
        for owner_path, _ in owners
        if owner_path in changed
    }
    for path in (changed | setter_paths_that_changed):
        code = sources.get(path)
        if code is None:
            continue
        variable_types: dict[str, str] = {}
        variable_patterns = (
            r"\b(?:let|var)\s+([A-Za-z_]\w*)\s*:\s*(?:any\s+|some\s+)?([A-Za-z_]\w*)\b",
            r"\b([A-Za-z_]\w*)\s*:\s*(?:inout\s+)?(?:any\s+|some\s+)?([A-Za-z_]\w*)\b",
            r"\b(?:let|var)\s+([A-Za-z_]\w*)\s*=\s*([A-Za-z_]\w*)\s*\(",
        )
        for pattern in variable_patterns:
            variable_types.update((match.group(1), match.group(2)) for match in re.finditer(pattern, code))

        mutation_pattern = re.compile(
            r"(?P<receiver>[A-Za-z_]\w*(?:\s*\.\s*[A-Za-z_]\w*)*)\s*\.\s*"
            r"(?P<property>[A-Za-z_]\w*)\s*(?:=(?!=)|\+=|-=|\*=|/=|%=|&=|\|=|\^=)"
        )
        for match in mutation_pattern.finditer(code):
            property_name = match.group("property")
            owners = setters.get(property_name, set())
            external_owners = [(owner_path, owner_type) for owner_path, owner_type in owners if owner_path != path]
            if not external_owners:
                continue
            receiver = re.sub(r"\s+", "", match.group("receiver"))
            receiver_root = receiver.split(".", 1)[0]
            receiver_type = variable_types.get(receiver_root)
            if receiver_root == "self":
                containing = [scope for scope in type_scopes_by_path[path] if scope[0] < match.start() < scope[1]]
                containing.sort(key=lambda scope: scope[1] - scope[0])
                receiver_type = containing[0][3] if containing else None
            known_owner_types = {owner_type for _, owner_type in owners if owner_type}
            matching_owners = [
                (owner_path, owner_type)
                for owner_path, owner_type in external_owners
                if (receiver_type and receiver_type == owner_type)
                or (receiver_root == owner_type)
                or (not receiver_type and len(known_owner_types) == 1)
            ]
            for owner_path, _ in matching_owners:
                issues.append(
                    f"Cross-file mutation of private(set) property '{property_name}' in "
                    f"{path.relative_to(ROOT).as_posix()}:{swift_line_number(code, match.start())}; "
                    f"setter is declared in {owner_path.relative_to(ROOT).as_posix()}."
                )

    enum_cases: dict[str, tuple[set[str], set[Path]]] = {}
    enum_members: dict[str, set[str]] = {}
    for path, code in sources.items():
        for opening, closing, kind, enum_name, _ in swift_type_scopes(code):
            if kind != "enum":
                continue
            cases, owners = enum_cases.get(enum_name, (set(), set()))
            body = code[opening + 1:closing]
            header_start = max(code.rfind("}", 0, opening), code.rfind(";", 0, opening)) + 1
            header = code[header_start:opening]
            members = enum_members.setdefault(enum_name, set())
            members.update(re.findall(r"\b(?:static\s+)?(?:func|var|let)\s+([A-Za-z_]\w*)", body))
            if "CaseIterable" in header:
                members.add("allCases")
            for declaration in re.finditer(r"\bcase\s+([^\n;]+)", body):
                before_case = body[:declaration.start()]
                if before_case.count("{") != before_case.count("}"):
                    continue
                group = declaration.group(1)
                depth = 0
                start = 0
                segments: list[str] = []
                for index, char in enumerate(group):
                    if char == "(":
                        depth += 1
                    elif char == ")":
                        depth = max(0, depth - 1)
                    elif char == "," and depth == 0:
                        segments.append(group[start:index])
                        start = index + 1
                segments.append(group[start:])
                for segment in segments:
                    case_match = re.match(r"\s*([A-Za-z_]\w*)", segment)
                    if case_match:
                        cases.add(case_match.group(1))
            if cases:
                owners.add(path)
                enum_cases[enum_name] = (cases, owners)

    for enum_name, (cases, owners) in enum_cases.items():
        scan_paths = set(sources) if owners & changed else changed
        reference = re.compile(rf"\b{re.escape(enum_name)}\s*\.\s*([A-Za-z_]\w*)\b")
        for path in scan_paths:
            code = sources.get(path)
            if code is None:
                continue
            for match in reference.finditer(code):
                case_name = match.group(1)
                if case_name == "self":
                    continue
                if case_name not in cases and case_name not in enum_members.get(enum_name, set()):
                    issues.append(
                        f"Unknown {enum_name} case '{case_name}' referenced in "
                        f"{path.relative_to(ROOT).as_posix()}:{swift_line_number(code, match.start())}."
                    )
    return issues


def asset_check() -> list[str]:

    issues: list[str] = []
    catalogs = ROOT / "KagiStore/Resources/Assets.xcassets"
    contents_files = sorted(catalogs.rglob("Contents.json"))
    if not contents_files:
        return ["No Contents.json files found under the main asset catalog."]
    for contents in contents_files:
        try:
            data = json.loads(contents.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            issues.append(f"Invalid asset catalog JSON {contents.relative_to(ROOT)}: {error}")
            continue
        for image in data.get("images", []):
            filename = image.get("filename")
            if filename and not (contents.parent / filename).is_file():
                issues.append(f"Missing asset {filename!r} referenced by {contents.relative_to(ROOT)}")
    icon = catalogs / "AppIcon.appiconset/icon-1024.png"
    if not icon.is_file():
        issues.append("Primary 1024-point AppIcon source is missing.")
    else:
        try:
            header = icon.read_bytes()[:24]
            if header[:8] != b"\x89PNG\r\n\x1a\n" or struct.unpack(">II", header[16:24]) != (1024, 1024):
                issues.append("Primary AppIcon source is not a valid 1024x1024 PNG.")
        except OSError as error:
            issues.append(f"Could not read primary AppIcon source: {error}")
    return issues


def plist_check() -> list[str]:
    issues: list[str] = []
    info = ROOT / "KagiStore/Resources/Info.plist"
    try:
        import plistlib
        with info.open("rb") as stream:
            document = plistlib.load(stream)
        schemes = {
            scheme
            for entry in document.get("CFBundleURLTypes", [])
            for scheme in entry.get("CFBundleURLSchemes", [])
        }
        if "$(URL_SCHEME)" not in schemes:
            issues.append("Info.plist does not declare the generated URL_SCHEME placeholder.")
    except Exception as error:  # plistlib reports several format-specific exceptions
        issues.append(f"Invalid app Info.plist: {error}")
    for entitlement in sorted(ROOT.glob("KagiStore*/**/*.entitlements")):
        try:
            import plistlib
            with entitlement.open("rb") as stream:
                plistlib.load(stream)
        except Exception as error:
            issues.append(f"Invalid entitlements plist {entitlement.relative_to(ROOT)}: {error}")
    for privacy in sorted(ROOT.rglob("PrivacyInfo.xcprivacy")):
        try:
            import plistlib
            with privacy.open("rb") as stream:
                plistlib.load(stream)
        except Exception as error:
            issues.append(f"Invalid privacy manifest {privacy.relative_to(ROOT)}: {error}")
    return issues


def is_git_ignored_path(path: Path) -> bool:
    relative = path.relative_to(ROOT).as_posix()
    return subprocess.run(
        ["git", "check-ignore", "-q", "--", relative],
        cwd=ROOT,
        check=False,
    ).returncode == 0


def localization_check() -> list[str]:
    issues: list[str] = []
    for folder in sorted(ROOT.rglob("*.lproj")):
        if not folder.is_dir() or is_git_ignored_path(folder):
            continue
        if not list(folder.glob("*.strings")) and not list(folder.glob("*.stringsdict")):
            issues.append(f"Localization directory has no strings resources: {folder.relative_to(ROOT)}")
    return issues


def local_build_inputs_check() -> list[str]:
    """Fail early if the checked-in SwiftPM binaries or zsign sources are incomplete."""
    issues: list[str] = []
    package_manifest = ROOT / "KagiStoreCore/Package.swift"
    manifest_text = package_manifest.read_text(encoding="utf-8") if package_manifest.is_file() else ""
    if '.package(path: "Dependencies/OpenSSL")' not in manifest_text:
        issues.append("KagiStoreCore must resolve its OpenSSL package from the checked-in Dependencies directory.")
    for relative in (
        "KagiStoreCore/Sources/Standard/Native/swift/zsign.mm",
        "KagiStoreCore/Sources/Standard/Native/swift/zsign.hpp",
    ):
        if not (ROOT / relative).is_file():
            issues.append(f"Missing in-tree zsign source required by SwiftPM: {relative}")

    openssl = ROOT / "KagiStoreCore/Dependencies/OpenSSL/Frameworks/OpenSSL.xcframework"
    try:
        import plistlib
        with (openssl / "Info.plist").open("rb") as stream:
            libraries = plistlib.load(stream)["AvailableLibraries"]
        required = {("ios", None, "arm64"), ("ios", "simulator", "arm64"), ("macos", None, "arm64")}
        present = set()
        for library in libraries:
            platform = library.get("SupportedPlatform")
            variant = library.get("SupportedPlatformVariant")
            for architecture in library.get("SupportedArchitectures", []):
                present.add((platform, variant, architecture))
            binary = openssl / library["LibraryIdentifier"] / library["BinaryPath"]
            if not binary.is_file():
                issues.append(f"OpenSSL XCFramework binary is missing: {binary.relative_to(ROOT)}")
        missing = required - present
        if missing:
            issues.append(f"OpenSSL XCFramework is missing required CI slices: {sorted(missing)}")
    except (OSError, KeyError, TypeError, ValueError) as error:
        issues.append(f"Could not validate the checked-in OpenSSL XCFramework: {error}")

    # CI does not need private TLS identities or an extracted Vendor/ directory.
    # ElleKit is optional to unsigned builds; setup-deps verifies its pinned archive
    # when present and stages a non-secret marker if the optional archive is absent.
    return issues


def _swiftpm_target_blocks(manifest: str) -> list[str]:
    """Extract .target(...) and .testTarget(...) declarations without matching nested calls."""
    blocks: list[str] = []
    declaration = re.compile(r"\.(?:test)?target\s*\(")
    for match in declaration.finditer(manifest):
        opening = manifest.find("(", match.start())
        depth = 0
        in_string = False
        escaped = False
        for index in range(opening, len(manifest)):
            char = manifest[index]
            if in_string:
                if escaped:
                    escaped = False
                elif char == "\\":
                    escaped = True
                elif char == '"':
                    in_string = False
                continue
            if char == '"':
                in_string = True
            elif char == "(":
                depth += 1
            elif char == ")":
                depth -= 1
                if depth == 0:
                    blocks.append(manifest[opening + 1:index])
                    break
    return blocks


def mixed_language_swiftpm_target_issues(manifest: str, package_root: Path) -> list[str]:
    """Report SwiftPM targets that include both Swift and C-family implementations."""
    swift_suffixes = {".swift"}
    c_family_suffixes = {".c", ".cc", ".cpp", ".m", ".mm"}
    issues: list[str] = []
    for block in _swiftpm_target_blocks(manifest):
        name_match = re.search(r'\bname\s*:\s*"([^"]+)"', block)
        path_match = re.search(r'\bpath\s*:\s*"([^"]+)"', block)
        if name_match is None:
            continue
        name = name_match.group(1)
        target_dir = package_root / (path_match.group(1) if path_match else f"Sources/{name}")
        sources_match = re.search(r'\bsources\s*:\s*\[([^]]*)\]', block, re.DOTALL)
        exclude_match = re.search(r'\bexclude\s*:\s*\[([^]]*)\]', block, re.DOTALL)
        exclusions = re.findall(r'"([^"]+)"', exclude_match.group(1)) if exclude_match else []
        if sources_match:
            candidates = [target_dir / item for item in re.findall(r'"([^"]+)"', sources_match.group(1))]
        elif target_dir.is_dir():
            candidates = list(target_dir.rglob("*"))
        else:
            candidates = []
        language_kinds: set[str] = set()
        for source in candidates:
            if not source.is_file():
                continue
            try:
                relative = source.relative_to(target_dir).as_posix()
            except ValueError:
                continue
            if any(relative == excluded or relative.startswith(excluded.rstrip("/") + "/") for excluded in exclusions):
                continue
            suffix = source.suffix.lower()
            if suffix in swift_suffixes:
                language_kinds.add("Swift")
            elif suffix in c_family_suffixes:
                language_kinds.add("C-family")
        if len(language_kinds) > 1:
            issues.append(
                f"SwiftPM target '{name}' mixes Swift and C-family source files under "
                f"{target_dir.relative_to(package_root).as_posix()}; split the sources into separate targets."
            )
    return issues


def c_global_function_definitions(source: str) -> set[str]:
    """Return externally linked C function and file-scope object definitions."""
    code = re.sub(r"/\*.*?\*/|//[^\n]*", " ", source, flags=re.DOTALL)
    code = re.sub(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'', '""', code)
    # Blank function/struct bodies. This keeps only file-scope declarations visible to the
    # patterns below, so calls and local variables cannot masquerade as global definitions.
    top_level = list(code)
    brace_depth = 0
    for index, char in enumerate(code):
        if char == "{":
            brace_depth += 1
        elif char == "}":
            if brace_depth:
                brace_depth -= 1
            top_level[index] = " "
        elif brace_depth:
            if char != "\n":
                top_level[index] = " "
    code = "".join(top_level)
    definitions: set[str] = set()
    signature = re.compile(
        r"(?m)^[ \t]*(?!static\b|typedef\b|if\b|while\b|for\b|switch\b|else\b|return\b)"
        r"(?:[A-Za-z_]\w*|\*)[\w\s*]*?\b([A-Za-z_]\w*)[ \t]*\("
    )
    for match in signature.finditer(code):
        opening = code.find("(", match.start(), match.end())
        depth = 0
        closing = None
        for index in range(opening, len(code)):
            if code[index] == "(":
                depth += 1
            elif code[index] == ")":
                depth -= 1
                if depth == 0:
                    closing = index
                    break
        if closing is not None and re.match(r"\s*(?:__attribute__\s*\(.*?\)\s*)*\{", code[closing + 1:], re.DOTALL):
            definitions.add(match.group(1))
    # File-scope object definitions are externally visible by default. Limit this to ordinary
    # one-line declarations; prototypes, typedefs, and explicitly static/extern objects skip.
    objects = re.compile(
        r"(?m)^(?!static\b|extern\b|typedef\b|struct\b|union\b|enum\b|#)"
        r"(?:const\s+|volatile\s+|unsigned\s+|signed\s+|long\s+|short\s+)*"
        r"[A-Za-z_]\w*(?:[ \t]+|[ \t]*\*[ \t]*)"
        r"([A-Za-z_]\w*)[ \t]*(?:\[[^;]*?\])?[ \t]*(?:=[^;]*)?;"
    )
    definitions.update(match.group(1) for match in objects.finditer(code))
    return definitions


def cross_target_c_global_symbol_issues(
    manifest: str, package_root: Path, source_overrides: dict[str, dict[str, str]] | None = None
) -> list[str]:
    """Reject duplicate external C symbols defined by distinct SwiftPM targets."""
    owners: dict[str, tuple[str, str]] = {}
    issues: list[str] = []
    for block in _swiftpm_target_blocks(manifest):
        name_match = re.search(r'\bname\s*:\s*"([^"]+)"', block)
        path_match = re.search(r'\bpath\s*:\s*"([^"]+)"', block)
        if name_match is None:
            continue
        target = name_match.group(1)
        target_dir = package_root / (path_match.group(1) if path_match else f"Sources/{target}")
        if source_overrides is not None:
            contents = source_overrides.get(target, {})
            sources = [(Path(path), text) for path, text in contents.items() if Path(path).suffix.lower() == ".c"]
        else:
            sources_match = re.search(r'\bsources\s*:\s*\[([^]]*)\]', block, re.DOTALL)
            exclude_match = re.search(r'\bexclude\s*:\s*\[([^]]*)\]', block, re.DOTALL)
            exclusions = re.findall(r'"([^"]+)"', exclude_match.group(1)) if exclude_match else []
            candidates = (
                [target_dir / item for item in re.findall(r'"([^"]+)"', sources_match.group(1))]
                if sources_match else list(target_dir.rglob("*.c")) if target_dir.is_dir() else []
            )
            sources = []
            for path in candidates:
                if path.suffix.lower() != ".c" or not path.is_file():
                    continue
                relative = path.relative_to(target_dir).as_posix()
                if any(relative == excluded or relative.startswith(excluded.rstrip("/") + "/") for excluded in exclusions):
                    continue
                try:
                    sources.append((path, path.read_text(encoding="utf-8")))
                except OSError:
                    continue
        aliases: dict[str, str] = {}
        if source_overrides is None and target_dir.is_dir():
            for header in target_dir.rglob("*.h"):
                try:
                    header_text = header.read_text(encoding="utf-8")
                except OSError:
                    continue
                aliases.update(re.findall(r"(?m)^\s*#\s*define\s+([A-Za-z_]\w*)\s+([A-Za-z_]\w*)\s*$", header_text))
        for path, source in sources:
            for symbol in c_global_function_definitions(source):
                emitted = aliases.get(symbol, symbol)
                location = path.as_posix()
                previous = owners.get(emitted)
                if previous is not None and previous[0] != target:
                    issues.append(
                        f"Duplicate external C symbol '{emitted}' is defined in SwiftPM targets "
                        f"'{previous[0]}' ({previous[1]}) and '{target}' ({location}); rename or isolate the symbol."
                    )
                else:
                    owners[emitted] = (target, location)
    return issues

def compression_linker_setting_issues(manifest: str) -> list[str]:
    """Require the Compression system library rather than a nonexistent framework."""
    issues: list[str] = []
    if re.search(r'\.linkedFramework\s*\(\s*"Compression"\s*\)', manifest):
        issues.append(
            'KagiStoreCore must link Compression as .linkedLibrary("compression"), '
            'not .linkedFramework("Compression").'
        )
    if not re.search(r'\.linkedLibrary\s*\(\s*"compression"\s*\)', manifest):
        issues.append('KagiStoreCore is missing .linkedLibrary("compression") for Apple Compression APIs.')
    return issues


def check_compression_linker_setting() -> list[str]:
    manifest_path = ROOT / "KagiStoreCore/Package.swift"
    try:
        manifest = manifest_path.read_text(encoding="utf-8")
    except OSError as error:
        return [f"Could not read SwiftPM manifest {manifest_path.relative_to(ROOT)}: {error}"]
    return compression_linker_setting_issues(manifest)


def check_cross_target_c_global_symbols() -> list[str]:
    package_root = ROOT / "KagiStoreCore"
    manifest_path = package_root / "Package.swift"
    try:
        manifest = manifest_path.read_text(encoding="utf-8")
    except OSError as error:
        return [f"Could not read SwiftPM manifest {manifest_path.relative_to(ROOT)}: {error}"]
    return cross_target_c_global_symbol_issues(manifest, package_root)


def check_mixed_language_swiftpm_targets() -> list[str]:
    package_root = ROOT / "KagiStoreCore"
    manifest_path = package_root / "Package.swift"
    try:
        manifest = manifest_path.read_text(encoding="utf-8")
    except OSError as error:
        return [f"Could not read SwiftPM manifest {manifest_path.relative_to(ROOT)}: {error}"]
    return mixed_language_swiftpm_target_issues(manifest, package_root)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--staged", action="store_true", help="Scan staged files only (for local hooks).")
    parser.add_argument("--fix", action="store_true", help="Apply safe deterministic Swift and whitespace fixes before checks.")
    args = parser.parse_args()
    fixed_paths = apply_swift_preflight_fixes(args.staged) if args.fix else []
    if fixed_paths:
        for path in fixed_paths:
            print(f"Applied deterministic preflight fixes: {path}")
    paths = tracked_paths(args.staged)
    complexity_warnings = swift_view_property_complexity_warnings()
    issues = security_check(paths)
    issues.extend(check_mixed_language_swiftpm_targets())
    issues.extend(check_cross_target_c_global_symbols())
    issues.extend(check_compression_linker_setting())
    issues.extend(check_swift_static_guards(static_guard_swift_paths(args.staged)))
    issues.extend(check_repository_duplicate_swift_declarations())
    issues.extend(check_repository_section_headers())
    issues.extend(check_pasteboard_detection_callbacks())
    issues.extend(check_swift6_concurrency_guards(args.staged))
    issues.extend(check_cross_file_symbol_guards(args.staged))
    if not args.staged:
        website = subprocess.run(
            [sys.executable, str(ROOT / "scripts/verify-website.py")],
            cwd=ROOT, text=True, capture_output=True, check=False,
        )
        if website.returncode:
            issues.extend(line.removeprefix("ERROR: ") for line in website.stderr.splitlines() if line)
        issues.extend(asset_check())
        issues.extend(plist_check())
        issues.extend(localization_check())
        issues.extend(local_build_inputs_check())
    for warning in complexity_warnings:
        print(f"WARNING: {warning}", file=sys.stderr)
    if issues or complexity_warnings:
        for issue in issues:
            print(f"ERROR: {issue}", file=sys.stderr)
        return 1
    print(f"CI preflight passed ({len(paths)} tracked/untracked candidate paths checked).")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
