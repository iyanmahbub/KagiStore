#!/usr/bin/env python3
"""Normalize commit messages while retaining factual change context."""
from __future__ import annotations

import re
import subprocess
import sys
import tempfile
from pathlib import Path

ALLOWED_TYPES = {"feat", "fix", "refactor", "perf", "test", "docs", "build", "ci", "chore", "style", "revert"}
TRAILER = re.compile(
    r"^(?:Co-authored-by|Signed-off-by|Generated-by|Assisted-by):\s*.*$|^Generated with\b.*$",
    re.IGNORECASE,
)
ATTRIBUTION = re.compile(r"\b(?:bots?|A\.I\.|AI|Arena(?:\.ai)?|agents?)\b", re.IGNORECASE)
CONVENTIONAL = re.compile(r"^([A-Za-z]+)(?:\(([^()]*)\))?:\s*(.*)$")
FILLER = re.compile(
    r"^(?:(?:please\s+)?(?:wip|misc(?:ellaneous)?|update|changes?|work in progress)\s*:?\s*|"
    r"(?:#\d+\s*)|(?:\[(?:skip|no)[ -]ci\]\s*))",
    re.IGNORECASE,
)
GENERIC_SUMMARY = re.compile(r"^(?:update (?:the )?(?:repository|files?|changes?)|changes?|misc|wip)$", re.IGNORECASE)
IMPERATIVE_VERBS = {
    "add", "adapt", "address", "allow", "apply", "avoid", "build", "cache", "change", "check", "cover",
    "clean", "configure", "connect", "correct", "create", "define", "detect", "document", "enable",
    "enforce", "ensure", "exclude", "expose", "extract", "fix", "gate", "generate", "handle", "harden",
    "improve", "include", "isolate", "keep", "limit", "make", "move", "normalize", "organize",
    "parse", "persist", "prevent", "provide", "publish", "remove", "replace", "restore", "route",
    "run", "save", "scope", "secure", "set", "share", "simplify", "split", "support", "test",
    "update", "validate", "verify", "wire", "use",
}


def git(*args: str, check: bool = True) -> str:
    return subprocess.check_output(["git", *args], text=True, encoding="utf-8", stderr=subprocess.DEVNULL).strip() if check else subprocess.run(
        ["git", *args], text=True, encoding="utf-8", stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=False
    ).stdout.strip()


def changed_paths(staged: bool) -> list[str]:
    if staged:
        raw = git("diff", "--cached", "--name-only", "--diff-filter=ACMR", "-z")
        return [path for path in raw.split("\0") if path]
    raw = subprocess.check_output(
        ["git", "diff-tree", "--no-commit-id", "--name-only", "-r", "HEAD"],
        text=True,
        encoding="utf-8",
    )
    return [path for path in raw.splitlines() if path]


def path_scope(paths: list[str]) -> str:
    if not paths:
        return "repo"
    first = paths[0].split("/")
    root = first[0].lower().lstrip(".")
    if root == "kagistorecore":
        return "core"
    if root == "kagistore":
        return "app"
    if root == "kagistorewidgets":
        return "widget"
    if root == "kagistoreshare":
        return "share"
    if root in {"scripts", "github"}:
        return "ci" if root == "github" else "scripts"
    if root in {"docs", "config"}:
        return root
    if root.endswith("tests") or "tests" in root:
        return "tests"
    return root or "repo"


def derived_summary(paths: list[str]) -> tuple[str, str, str]:
    scope = path_scope(paths)
    if not paths:
        return "chore", "repo", "update repository metadata"
    top_levels = sorted({path.split("/", 1)[0].lstrip(".") for path in paths})
    if len(top_levels) == 1:
        detail = f"files under {top_levels[0]}"
    elif len(top_levels) <= 3:
        detail = "files across " + ", ".join(top_levels[:-1]) + (" and " if len(top_levels) > 1 else "") + top_levels[-1]
    else:
        detail = f"{len(paths)} files across {', '.join(top_levels[:3])} and other top-level paths"
    if any("Tests" in path or "/Tests/" in path for path in paths):
        kind = "test"
    elif any(path.startswith(".github/") for path in paths):
        kind = "ci"
    elif any(path.startswith("docs/") or path.endswith((".md", ".rst")) for path in paths):
        kind = "docs"
    elif any(path.endswith((".yml", ".yaml", ".xcconfig", ".plist")) or path == "project.yml" for path in paths):
        kind = "build"
    elif any(path.endswith(".swift") for path in paths):
        kind = "fix"
    else:
        kind = "chore"
    return kind, scope, f"update {detail}"


def clean_lines(message: str) -> list[str]:
    cleaned: list[str] = []
    for line in message.splitlines():
        stripped = line.strip()
        if not stripped or TRAILER.fullmatch(stripped):
            continue
        if ATTRIBUTION.search(stripped):
            stripped = ATTRIBUTION.sub("", stripped)
            stripped = re.sub(r"\b(?:by|with|from|via|assisted)\b", "", stripped, flags=re.IGNORECASE)
            stripped = re.sub(r"[()<>:,;\[\]-]+", " ", stripped)
            stripped = re.sub(r"\s+", " ", stripped).strip()
        if stripped:
            cleaned.append(stripped)
    return cleaned


def normalize_subject(subject: str, paths: list[str]) -> str:
    subject = subject.strip()
    subject = re.sub(r"\s+\(#\d+\)$", "", subject)
    subject = re.sub(r"\s+\[(?:skip|no)[ -]ci\]$", "", subject, flags=re.IGNORECASE)
    match = CONVENTIONAL.fullmatch(subject)
    if match:
        kind = match.group(1).lower()
        scope = (match.group(2) or "").strip().lower()
        scope = ATTRIBUTION.sub("", scope)
        summary = match.group(3).strip()
        if kind not in ALLOWED_TYPES:
            kind = "chore"
        summary = FILLER.sub("", summary).strip()
        summary = re.sub(r"\s+", " ", summary).rstrip(" .")
        if not summary or GENERIC_SUMMARY.fullmatch(summary):
            _, derived_scope, summary = derived_summary(paths)
            scope = scope or derived_scope
        if scope:
            scope = re.sub(r"[^a-z0-9-]+", "-", scope).strip("-") or "repo"
    else:
        kind, scope, summary = derived_summary(paths)
        if subject:
            # Preserve a concise imperative message when it is not a known filler.
            candidate = FILLER.sub("", subject).strip()
            if candidate and not GENERIC_SUMMARY.fullmatch(candidate):
                summary = candidate.rstrip(" .")
    summary = re.sub(r"\s+", " ", summary).strip().rstrip(".")
    summary = ATTRIBUTION.sub("", summary)
    summary = re.sub(r"\s+", " ", summary).strip(" .")
    imperative = {
        "added": "add", "fixed": "fix", "updated": "update", "implemented": "implement",
        "created": "create", "removed": "remove", "improved": "improve", "refactored": "refactor",
        "optimized": "optimize", "polished": "polish", "configured": "configure",
    }
    for past_tense, command in imperative.items():
        if summary.lower() == past_tense or summary.lower().startswith(past_tense + " "):
            summary = command + summary[len(past_tense):]
            break
    if summary.split(" ", 1)[0].lower() not in IMPERATIVE_VERBS:
        _, derived_scope, summary = derived_summary(paths)
        scope = scope or derived_scope
    if not summary:
        _, scope, summary = derived_summary(paths)
    prefix = f"{kind}({scope}): " if scope else f"{kind}: "
    available = 72 - len(prefix)
    if len(summary) > available:
        summary = summary[:available].rsplit(" ", 1)[0].rstrip(" .")
    if not summary:
        summary = "update files"
    summary = summary[0].lower() + summary[1:]
    return prefix + summary


def normalize(message: str, paths: list[str]) -> str:
    lines = clean_lines(message)
    original_subject = lines[0] if lines else ""
    subject = normalize_subject(original_subject, paths)
    body = lines[1:]
    # Preserve useful body text, but do not leave a bot-only attribution as a blank section.
    if not body:
        if paths:
            _, _, summary = derived_summary(paths)
            detail = summary.removeprefix("update ")
            body = [f"Changes cover {detail}."]
        else:
            body = ["No changed paths were reported by Git."]
    result = subject + "\n\n" + "\n".join(body) + "\n"
    result_lines = result.splitlines()
    if len(result_lines[0]) > 72 or result_lines[0].endswith("."):
        raise ValueError("Normalized subject violates the 72-character Conventional Commit limit.")
    if any(TRAILER.fullmatch(line.strip()) for line in result_lines) or ATTRIBUTION.search(result):
        raise ValueError("Normalized commit message still contains an attribution or trailer.")
    return result


def amend_head(message: str) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", newline="\n", delete=False) as stream:
        stream.write(message)
        path = Path(stream.name)
    try:
        subprocess.run(["git", "commit", "--amend", "-F", str(path)], check=True)
    finally:
        path.unlink(missing_ok=True)


def main() -> int:
    branch = git("branch", "--show-current", check=False)
    if branch == "main":
        print("Commit message normalization is disabled on main.")
        return 0
    if len(sys.argv) == 3 and sys.argv[1] == "--message-file":
        message_path = Path(sys.argv[2])
        paths = changed_paths(staged=True)
        message_path.write_text(normalize(message_path.read_text(encoding="utf-8"), paths), encoding="utf-8")
        return 0
    if len(sys.argv) != 1:
        print("usage: commit-hygiene.py [--message-file PATH]", file=sys.stderr)
        return 2
    current = git("log", "-1", "--format=%B")
    paths = changed_paths(staged=False)
    normalized = normalize(current, paths)
    if normalized.strip() == current.strip():
        print("Latest commit message already satisfies commit hygiene.")
        return 0
    amend_head(normalized)
    print(f"Normalized latest commit: {normalized.splitlines()[0]}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
