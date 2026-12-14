#!/usr/bin/env python3
"""Apply conservative deterministic and optional provider-assisted Swift build repairs.

The script deliberately never fails the repair job: CI remains authoritative, and
its cross-run signature guard decides whether another verification cycle is useful.
"""
from __future__ import annotations

import difflib
import json
import math
import os
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request
from collections import defaultdict
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_LOG = ROOT / "build_error.log"
SUMMARY_PATH = ROOT / "autofix_summary.md"
MAX_FAILURE_FILES = 6
MAX_FILE_BYTES = 90_000
MAX_PROMPT_BYTES = 300_000
REPAIR_MARKER_SUBJECT = "fix(ci): repair failed build"


def repair_marker_is_current_head() -> bool:
    """Avoid a second automated edit pass when CI failed on its repair commit."""
    try:
        subject = subprocess.check_output(
            ["git", "log", "-1", "--format=%s"],
            cwd=ROOT,
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        return False
    return subject == REPAIR_MARKER_SUBJECT


# Symbol-to-framework mapping is intentionally explicit: importing every Apple
# framework into every file can make a good build fail on unavailable modules.
SYMBOL_IMPORTS: dict[str, str] = {}
_SYMBOL_GROUPS = {
    "CryptoKit": "AES AESGCM ChaChaPoly HKDF HMAC P256 P384 RSA SHA1 SHA256 SHA384 SHA512 SymmetricKey SharedSecret CryptoKitError",
    "UniformTypeIdentifiers": "UTType UTTypeConformsTo UTTypeItem URLResourceValues",
    "BackgroundTasks": "BGAppRefreshTask BGAppRefreshTaskRequest BGProcessingTask BGProcessingTaskRequest BGTask BGTaskScheduler",
    "AuthenticationServices": "ASAuthorization ASAuthorizationAppleIDCredential ASAuthorizationAppleIDProvider ASAuthorizationController ASAuthorizationControllerDelegate ASAuthorizationError ASWebAuthenticationSession",
    "SwiftData": "Attribute FetchDescriptor ModelContainer ModelContext ModelContextTransaction ModelConfiguration ModelDescriptor ModelError ModelStorage Profile Query Relationship Schema SortDescriptor StoredModel SwiftData",
    "Combine": "AnyCancellable AnyPublisher AnySubscriber CurrentValueSubject ObservableObject PassthroughSubject Published Subscribers",
    "Network": "NWConnection NWEndpoint NWListener NWParameters NWPath NWPathMonitor NWProtocolTCP NWProtocolTLS",
    "Security": "SecAccessControl SecCertificate SecIdentity SecItemCopyMatching SecItemDelete SecItemUpdate SecKey SecKeyCreateRandomKey SecPolicy SecRandomCopyBytes SecTrust Security",
    "LocalAuthentication": "LABiometryType LAContext LAError LAPolicy LocalAuthentication",
    "WidgetKit": "TimelineEntry TimelineProvider Widget WidgetCenter WidgetConfiguration WidgetFamily WidgetKit WidgetBundle",
    "ActivityKit": "Activity ActivityAttributes ActivityContent ActivityKit ActivityState",
    "Foundation": "Bundle Calendar CharacterSet Codable CodingKeys Data Date Decodable Decimal Dictionary DispatchQueue Encoder FileManager FileHandle FileManager URL URLComponents URLRequest URLSession UUID UserDefaults JSONDecoder JSONEncoder JSONSerialization Locale Logger NSObject NumberFormatter OperationQueue ProcessInfo PropertyListDecoder PropertyListEncoder PropertyListSerialization Result String Timer URLCache URLCredential URLResponse UserDefaults",
    "SwiftUI": "AccessibilityReduceMotion App AppStorage Animation AnyView Binding Button Color Environment EnvironmentObject FocusState Font ForEach Form GeometryReader Group HStack Image Label LazyVGrid LazyVStack List Menu Namespace NavigationLink NavigationStack ObservedObject Picker ProgressView Query ScrollView SecureField Shape SheetState State StateObject Stepper StringProtocol TabView Text TextField Toggle ToolbarItem ToolbarItemGroup Transaction View ViewBuilder ViewThatFits VStack ZStack",
    "UIKit": "UIApplication UIBackgroundTaskIdentifier UIImpactFeedbackGenerator UIImage UIImagePickerController UINotificationFeedbackGenerator UIPasteboard UIScreen UIScrollView UITableView UIView UIViewController UIDevice UIWindow",
    "KagiStoreCore": "KagiStoreCore",
    "Signing": "AppleIDSigningService AnisetteGenerator CertificateSigningService UDIDMatcher",
    "Storage": "KeychainVault SecretVaulting",
    "KagiFoundation": "KagiError",
    "Archives": "ZipArchiveService",
}
for _module, _symbols in _SYMBOL_GROUPS.items():
    for _symbol in _symbols.split():
        SYMBOL_IMPORTS[_symbol] = _module

ERROR_RE = re.compile(
    r"^(?P<path>[^\n:]+\.swift):(?P<line>\d+)(?::\d+)?:\s*"
    r"(?P<severity>error|warning|note):\s*(?P<message>.*)$",
    re.IGNORECASE | re.MULTILINE,
)
NO_MODULE_RE = re.compile(r"(?:no such module|could not find module)\s+['\"]([^'\"]+)['\"]", re.I)
MISSING_SYMBOL_PATTERNS = (
    re.compile(r"cannot find (?:type|class|struct|enum|protocol|actor|macro) ['\"]([^'\"]+)['\"] in scope", re.I),
    re.compile(r"cannot find ['\"]([^'\"]+)['\"] in scope", re.I),
    re.compile(r"use of unresolved identifier ['\"]([^'\"]+)['\"]", re.I),
    re.compile(r"unknown type name ['\"]?([A-Za-z_][A-Za-z0-9_]*)", re.I),
)


def repo_file(raw_path: str) -> Path | None:
    """Resolve compiler-reported paths without allowing escape from ROOT."""
    candidate = Path(raw_path.strip())
    if not candidate.is_absolute():
        candidate = ROOT / candidate
    try:
        resolved = candidate.resolve(strict=True)
        resolved.relative_to(ROOT)
    except (OSError, ValueError):
        # Failed-run logs refer to the original GitHub runner checkout, while
        # repairs happen in an isolated worktree with a different absolute path.
        if not candidate.is_absolute():
            return None
        resolved = None
        markers = {"KagiStore", "KagiStoreCore", "KagiStoreWidgets", "KagiStoreShare"}
        for index, component in enumerate(candidate.parts):
            if component not in markers:
                continue
            mapped = ROOT.joinpath(*candidate.parts[index:])
            try:
                mapped = mapped.resolve(strict=True)
                mapped.relative_to(ROOT)
            except (OSError, ValueError):
                continue
            if mapped.is_file() and mapped.suffix == ".swift":
                resolved = mapped
                break
        if resolved is None:
            return None
    return resolved if resolved.is_file() and resolved.suffix == ".swift" else None


def parse_diagnostics(log_text: str) -> list[dict[str, Any]]:
    diagnostics: list[dict[str, Any]] = []
    for match in ERROR_RE.finditer(log_text):
        file_path = repo_file(match.group("path"))
        if file_path is None:
            continue
        try:
            relative = file_path.relative_to(ROOT).as_posix()
        except ValueError:
            continue
        diagnostics.append({
            "path": relative,
            "line": int(match.group("line")),
            "severity": match.group("severity").lower(),
            "message": match.group("message").strip(),
        })
    # XCTest failure logs often identify only a file and line rather than using
    # compiler diagnostic syntax. Capture those locations without accepting paths
    # outside the repository.
    for match in re.finditer(r"(?P<path>(?:[^\s:]+/)*[^\s:]+\.swift):(?P<line>\d+):\s*(?:error|failed|XCTAssert)", log_text, re.I):
        file_path = repo_file(match.group("path"))
        if file_path is None:
            continue
        relative = file_path.relative_to(ROOT).as_posix()
        diagnostics.append({"path": relative, "line": int(match.group("line")), "severity": "error", "message": "Test failure (see raw log)."})
    unique: dict[tuple[str, int, str], dict[str, Any]] = {}
    for item in diagnostics:
        unique[(item["path"], item["line"], item["message"])] = item
    return list(unique.values())


def import_block(lines: list[str]) -> tuple[int, list[str], int] | None:
    import_indexes = [
        i for i, line in enumerate(lines)
        if re.match(r"^\s*(?:(?:@testable|@preconcurrency)\s+)?import\s+", line)
    ]
    if not import_indexes:
        return None
    first = min(import_indexes)
    last = max(import_indexes)
    if any(
        line.strip()
        and not re.match(r"^\s*(?:(?:@testable|@preconcurrency)\s+)?import\s+", line)
        for line in lines[first:last + 1]
    ):
        # Insert beside the first import without crossing declarations or #if blocks.
        return (first, [lines[first]], first + 1)
    return (first, lines[first:last + 1], last + 1)


def import_module(line: str) -> str | None:
    match = re.match(r"\s*(?:(?:@testable|@preconcurrency)\s+)?import\s+([A-Za-z_][A-Za-z0-9_.]*)", line)
    return match.group(1) if match else None


def sorted_import_lines(imports: set[str]) -> list[str]:
    return sorted(imports, key=lambda value: ((import_module(value) or "").lower(), value.lower()))


def inject_imports(path: Path, wanted: set[str]) -> list[str]:
    """Add safe imports after the legal header, preserving declarations and order."""
    if not wanted:
        return []
    text = path.read_text(encoding="utf-8")
    lines = text.splitlines(keepends=True)
    block = import_block(lines)
    existing_modules = {import_module(line) for line in lines if import_module(line)}
    missing = sorted(module for module in wanted if module not in existing_modules)
    if not missing:
        return []
    additions = [f"import {module}\n" for module in missing]
    if block:
        start, old_block, end = block
        existing = {line for line in old_block if import_module(line)}
        merged = sorted_import_lines(existing | set(additions))
        lines[start:end] = merged
        if end < len(lines) and lines[end].strip():
            lines.insert(start + len(merged), "\n")
    else:
        # Keep copyright and leading documentation comments first.
        insertion = 0
        while insertion < len(lines) and (not lines[insertion].strip() or lines[insertion].lstrip().startswith("//")):
            insertion += 1
        lines[insertion:insertion] = additions + (["\n"] if insertion < len(lines) and lines[insertion].strip() else [])
    path.write_text("".join(lines), encoding="utf-8")
    return missing


def deterministic_import_fixes(log_text: str) -> list[tuple[str, list[str]]]:
    wanted_by_path: dict[str, set[str]] = defaultdict(set)
    for match in ERROR_RE.finditer(log_text):
        if match.group("severity").lower() != "error":
            continue
        path = repo_file(match.group("path"))
        if path is None:
            continue
        message = match.group("message")
        missing_modules = NO_MODULE_RE.findall(message)
        for module in missing_modules:
            if module in _SYMBOL_GROUPS or module in {"CryptoKit", "UniformTypeIdentifiers", "BackgroundTasks", "AuthenticationServices", "SwiftData", "Combine", "Network", "Security", "LocalAuthentication", "WidgetKit", "ActivityKit", "Foundation", "SwiftUI", "UIKit", "KagiStoreCore"}:
                wanted_by_path[path.relative_to(ROOT).as_posix()].add(module)
        for pattern in MISSING_SYMBOL_PATTERNS:
            symbol_match = pattern.search(message)
            if symbol_match:
                module = SYMBOL_IMPORTS.get(symbol_match.group(1))
                if module:
                    wanted_by_path[path.relative_to(ROOT).as_posix()].add(module)
    changed: list[tuple[str, list[str]]] = []
    for relative, wanted in sorted(wanted_by_path.items()):
        path = repo_file(relative)
        if path is None:
            continue
        added = inject_imports(path, wanted)
        if added:
            changed.append((relative, added))
    return changed


def compiler_error_remains(log_text: str) -> bool:
    return any(match.group("severity").lower() == "error" for match in ERROR_RE.finditer(log_text))


def diagnostic_context(source: str, line_number: int, radius: int = 25) -> str:
    lines = source.splitlines()
    center = max(1, min(line_number, max(1, len(lines))))
    first = max(1, center - radius)
    last = min(len(lines), center + radius)
    return "\n".join(f"{index:5d} | {lines[index - 1]}" for index in range(first, last + 1))


def failing_files(log_text: str) -> tuple[list[dict[str, Any]], list[str]]:
    diagnostics = parse_diagnostics(log_text)
    grouped: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for diagnostic in diagnostics:
        grouped[diagnostic["path"]].append(diagnostic)
    selected: list[dict[str, Any]] = []
    omitted: list[str] = []
    total_bytes = 0
    for relative, items in grouped.items():
        path = repo_file(relative)
        if path is None:
            continue
        size = path.stat().st_size
        if size > MAX_FILE_BYTES or total_bytes + size > MAX_PROMPT_BYTES:
            omitted.append(relative)
            continue
        try:
            source = path.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            omitted.append(relative)
            continue
        diagnostics_contexts = []
        for item in items:
            diagnostics_contexts.append(
                f"{item['severity'].upper()} {relative}:{item['line']}: {item['message']}\n"
                f"--- surrounding source lines (±25) ---\n{diagnostic_context(source, item['line'])}"
            )
        selected.append({
            "path": relative,
            "diagnostics": diagnostics_contexts,
            "source": source,
            "line_count": len(source.splitlines()),
        })
        total_bytes += size
        if len(selected) >= MAX_FAILURE_FILES:
            break
    return selected, omitted


def call_gemini(prompt: str, api_key: str) -> str:
    model = os.environ.get("GEMINI_MODEL", "gemini-2.5-pro")
    url = f"https://generativelanguage.googleapis.com/v1beta/models/{urllib.parse.quote(model, safe='')}:generateContent"
    payload = {
        "contents": [{"role": "user", "parts": [{"text": prompt}]}],
        "generationConfig": {"temperature": 0.1, "responseMimeType": "application/json"},
    }
    request = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "x-goog-api-key": api_key},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=90) as response:
        result = json.loads(response.read().decode("utf-8"))
    parts = result.get("candidates", [{}])[0].get("content", {}).get("parts", [])
    return "\n".join(part.get("text", "") for part in parts if isinstance(part, dict))


def call_github_models(prompt: str, token: str) -> str:
    endpoint = os.environ.get("GITHUB_MODELS_ENDPOINT", "").strip()
    endpoint = endpoint or "https://models.github.ai/inference/chat/completions"
    parts = urllib.parse.urlsplit(endpoint)
    if (
        parts.scheme != "https"
        or parts.hostname != "models.github.ai"
        or parts.username
        or parts.password
        or parts.query
        or parts.fragment
    ):
        raise ValueError("GITHUB_MODELS_ENDPOINT must be an HTTPS URL on models.github.ai")
    payload = {
        "model": os.environ.get("GITHUB_MODELS_MODEL", "").strip() or "openai/gpt-4.1-mini",
        "temperature": 0.1,
        "response_format": {"type": "json_object"},
        "messages": [
            {"role": "system", "content": "You are a cautious Swift 6 compiler and test repair assistant. Return only the requested JSON object."},
            {"role": "user", "content": prompt},
        ],
    }
    request = urllib.request.Request(
        endpoint,
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=90) as response:
        result = json.loads(response.read().decode("utf-8"))
    return result["choices"][0]["message"]["content"]


def call_openai(prompt: str, api_key: str) -> str:
    model = os.environ.get("OPENAI_MODEL", "gpt-4.1-mini")
    payload = {
        "model": model,
        "temperature": 0.1,
        "response_format": {"type": "json_object"},
        "messages": [
            {"role": "system", "content": "You are a cautious Swift 6 compiler and test repair assistant. Return only the requested JSON object."},
            {"role": "user", "content": prompt},
        ],
    }
    request = urllib.request.Request(
        "https://api.openai.com/v1/chat/completions",
        data=json.dumps(payload).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {api_key}"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=90) as response:
        result = json.loads(response.read().decode("utf-8"))
    return result["choices"][0]["message"]["content"]


def parse_model_json(raw: str) -> dict[str, str]:
    content = raw.strip()
    fenced = re.fullmatch(r"```(?:json)?\s*(.*?)\s*```", content, re.S | re.I)
    if fenced:
        content = fenced.group(1)
    value = json.loads(content)
    if not isinstance(value, dict) or not all(isinstance(k, str) and isinstance(v, str) for k, v in value.items()):
        raise ValueError("model response must be a JSON object mapping relative Swift paths to full file contents")
    return value


def is_sensitive_crypto_path(relative: str, source: str = "") -> bool:
    lowered = relative.lower()
    path_sensitive = any(
        token in lowered
        for token in ("crypto", "cryptography", "grandslam", "appleid", "keychain", "srp", "aesgcm")
    )
    source_sensitive = re.search(
        r"\b(?:CryptoKit|AES\.GCM|AES\.GCM\.SealedBox|GrandSlam|Keychain|SecItem(?:Add|CopyMatching|Delete|Update)|"
        r"SRP|sessionKey|session_key|signingRequest|certificateSigning)\b",
        source,
        re.IGNORECASE,
    )
    return path_sensitive or source_sensitive is not None


def _normalize_concurrency_line(line: str) -> str:
    line = re.sub(r"@(?:MainActor|Sendable|preconcurrency)\b", "", line)
    line = re.sub(r"@unchecked\s+Sendable\b", "", line)
    line = re.sub(r"\b(?:Sendable|isolated|nonisolated)\b", "", line)
    return re.sub(r"\s+", " ", line).strip()


def sensitive_logic_unchanged(old: str, new: str) -> bool:
    matcher = difflib.SequenceMatcher(a=old.splitlines(), b=new.splitlines(), autojunk=False)
    for operation, old_start, old_end, new_start, new_end in matcher.get_opcodes():
        if operation == "equal":
            continue
        old_lines = old.splitlines()[old_start:old_end]
        new_lines = new.splitlines()[new_start:new_end]
        if all(re.match(r"^\s*(?:(?:@testable|@preconcurrency)\s+)?import\s+", line) for line in old_lines + new_lines):
            continue
        if len(old_lines) == len(new_lines) and all(
            _normalize_concurrency_line(previous) == _normalize_concurrency_line(updated)
            and previous != updated
            for previous, updated in zip(old_lines, new_lines)
        ):
            continue
        return False
    return True


def apply_model_updates(updates: dict[str, str], allowed: set[str]) -> list[str]:
    applied: list[str] = []
    for relative, updated in updates.items():
        if relative not in allowed or not relative.endswith(".swift"):
            print(f"Autofix guard: rejected non-diagnostic path {relative!r}.", file=sys.stderr)
            continue
        candidate = Path(relative)
        if candidate.is_absolute() or any(part in ("", ".", "..") for part in candidate.parts):
            print(f"Autofix guard: rejected unsafe relative path {relative!r}.", file=sys.stderr)
            continue
        destination = ROOT / candidate
        if destination.is_symlink():
            print(f"Autofix guard: rejected symbolic-link path {relative!r}.", file=sys.stderr)
            continue
        try:
            resolved = destination.resolve(strict=True)
            resolved.relative_to(ROOT)
        except (OSError, ValueError):
            print(f"Autofix guard: rejected path outside repository {relative!r}.", file=sys.stderr)
            continue
        if not resolved.is_file():
            print(f"Autofix guard: rejected non-regular file {relative!r}.", file=sys.stderr)
            continue
        try:
            old = resolved.read_text(encoding="utf-8")
        except (OSError, UnicodeDecodeError):
            continue
        old_count = max(1, len(old.splitlines()))
        new_count = len(updated.splitlines())
        if new_count < math.ceil(old_count * 0.75):
            print(f"Autofix guard: rejected truncating update to {relative!r} ({old_count} -> {new_count} lines).", file=sys.stderr)
            continue
        if is_sensitive_crypto_path(relative, old) and not sensitive_logic_unchanged(old, updated):
            print(f"Autofix guard: rejected non-import/type/concurrency changes to crypto-sensitive file {relative!r}.", file=sys.stderr)
            continue
        if old != updated:
            resolved.write_text(updated, encoding="utf-8")
            applied.append(relative)
    return applied


def make_prompt(log_text: str, files: list[dict[str, Any]], omitted: list[str]) -> str:
    file_sections = []
    for item in files:
        diagnostics = "\n\n".join(item["diagnostics"])
        file_sections.append(
            f"### FILE: {item['path']} (full file, {item['line_count']} lines)\n"
            f"Exact diagnostics and requested ±25-line context:\n{diagnostics}\n\n"
            f"Full current file (return full updated content only if this file needs a fix):\n"
            f"<swift-source>\n{item['source']}\n</swift-source>"
        )
    clipped_log = log_text[-24_000:]
    omitted_text = ", ".join(omitted) if omitted else "none"
    return (
        "Repair the provided failing Swift sources conservatively. Preserve existing behavior and architecture. "
        "Respect Swift 6 strict concurrency (Sendable, @MainActor, actor isolation), resolve compiler errors and test assertions, "
        "and do not invent dependencies or APIs. Never alter cryptographic algorithms, protocol transcripts, keys, nonce/tag framing, "
        "Keychain policy, security checks, or signing business logic. If a safe repair is impossible, return {}. "
        "Return STRICT JSON only, mapping only changed relative .swift paths to their COMPLETE updated file contents: "
        "{\"relative/path/File.swift\": \"full updated file content\"}. Do not include Markdown or code fences.\n\n"
        f"Files omitted due to safety bounds: {omitted_text}\n\n"
        "Compiler/test log tail:\n<log>\n" + clipped_log + "\n</log>\n\n"
        "Failing source files:\n" + "\n\n".join(file_sections)
    )


def update_summary(deterministic: list[tuple[str, list[str]]], ai_files: list[str], note: str) -> None:
    rows = ["# CI Autofix Summary", "", "| Method | File(s) | Changes |", "|---|---|---|"]
    if deterministic:
        for path, modules in deterministic:
            rows.append(f"| Deterministic import resolver | `{path}` | Added: {', '.join(f'`{m}`' for m in modules)} |")
    if ai_files:
        for path in ai_files:
            rows.append(f"| Context-aware compiler/test healer | `{path}` | Guarded full-file update applied |")
    if not deterministic and not ai_files:
        rows.append("| None | — | No deterministic or AI edits were applied |")
    rows.extend(["", f"Status: {note}", ""])
    SUMMARY_PATH.write_text("\n".join(rows), encoding="utf-8")


def main() -> int:
    if repair_marker_is_current_head():
        note = "The current commit is an automated repair attempt; no second repair pass was started."
        update_summary([], [], note)
        print(f"CI autofix: 0 deterministic file(s), 0 guarded AI file(s). {note}")
        return 0

    log_path = Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else DEFAULT_LOG
    if not log_path.is_absolute():
        log_path = ROOT / log_path
    try:
        log_text = log_path.read_text(encoding="utf-8", errors="replace") if log_path.exists() else ""
    except OSError as error:
        update_summary([], [], f"Could not read diagnostics log ({type(error).__name__}); verification remains authoritative.")
        return 0

    deterministic = deterministic_import_fixes(log_text)
    ai_files: list[str] = []
    lint_findings = re.search(r"(?im)^.*\.swift:\d+(?::\d+)?:\s*warning:.*$", log_text)
    errors_remain = (
        compiler_error_remains(log_text)
        or lint_findings is not None
        or bool(re.search(r"\b(?:failed|XCTAssert|TEST FAILED)\b", log_text, re.I))
    )
    note = "Deterministic pass completed; build/test verification remains authoritative."
    if errors_remain:
        files, omitted = failing_files(log_text)
        api_key = (os.environ.get("GITHUB_MODELS_TOKEN") or os.environ.get("GITHUB_TOKEN") or "").strip()
        provider = "GitHub Models"
        if not api_key:
            api_key = os.environ.get("GEMINI_API_KEY", "").strip()
            provider = "Gemini"
        if not api_key:
            api_key = os.environ.get("OPENAI_API_KEY", "").strip()
            provider = "OpenAI"
        if not api_key:
            note = "No GitHub Models, Gemini, or OpenAI token is available; deterministic fixes completed and verification will retry."
        elif not files:
            note = "Failures remain, but no safe in-repository Swift source context was available for an external repair request."
        else:
            prompt = make_prompt(log_text, files, omitted)
            try:
                if provider == "GitHub Models":
                    response = call_github_models(prompt, api_key)
                elif provider == "Gemini":
                    response = call_gemini(prompt, api_key)
                else:
                    response = call_openai(prompt, api_key)
                updates = parse_model_json(response)
                ai_files = apply_model_updates(updates, {item["path"] for item in files})
                note = f"{provider} repair attempted; accepted {len(ai_files)} guarded update(s). Build/test verification remains authoritative."
            except (urllib.error.URLError, TimeoutError, ValueError, KeyError, IndexError, json.JSONDecodeError) as error:
                note = f"{provider} repair unavailable or invalid ({type(error).__name__}); verification will retry without AI changes."
            except Exception as error:  # Network providers and malformed responses must not abort deterministic recovery.
                note = f"{provider} repair failed safely ({type(error).__name__}); verification will retry without AI changes."
    update_summary(deterministic, ai_files, note)
    print(f"CI autofix: {len(deterministic)} deterministic file(s), {len(ai_files)} guarded AI file(s). {note}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
