#!/usr/bin/env python3
"""Guard workflow dispatch, concurrency, and local references without extra dependencies."""
from __future__ import annotations

import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW_DIR = ROOT / ".github/workflows"
LOCAL_ACTION = re.compile(r"^\s*uses:\s*\./\.github/actions/([^\s#]+)", re.MULTILINE)
INPUT_REFERENCE = re.compile(r"\binputs\.([A-Za-z_][A-Za-z0-9_]*)\b")
WORKFLOW_RUN = re.compile(r"\bgh\s+workflow\s+run\s+([A-Za-z0-9_.-]+\.ya?ml)\b")
ACTION_REF = re.compile(r"^\s*uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)@([0-9a-f]{40})\s+#\s*v(\d+)(?:\.\d+(?:\.\d+)?)?\s*$", re.MULTILINE)
ALLOWED_ACTION_MAJORS = {2, 4, 5}
REQUIRED_DISPATCH_OPTIONS = {
    "channel": ["auto", "dev", "nightly", "beta", "rc", "stable"],
    "action_mode": ["full-pipeline", "test-only", "build-ipa-only", "deploy-site-only"],
}


def event_block(text: str, event_name: str) -> str:
    lines = text.splitlines()
    start = next((i for i, line in enumerate(lines) if line == f"  {event_name}:"), None)
    if start is None:
        return ""
    end = start + 1
    while end < len(lines) and not re.match(r"^  [A-Za-z_][A-Za-z0-9_-]*:", lines[end]):
        end += 1
    return "\n".join(lines[start:end])


def input_block(event_text: str, input_name: str) -> str:
    match = re.search(rf"^      {re.escape(input_name)}:\s*$", event_text, re.MULTILINE)
    if not match:
        return ""
    start = match.end()
    next_input = re.search(r"^      [A-Za-z_][A-Za-z0-9_-]*:\s*$", event_text[start:], re.MULTILINE)
    end = start + next_input.start() if next_input else len(event_text)
    return event_text[start:end]


def trigger_input_names(text: str) -> set[str]:
    """Collect declared dispatch/workflow_call input keys by their YAML indentation."""
    names: set[str] = set()
    in_events = False
    in_input_map = False
    for line in text.splitlines():
        if line == "on:" or line == '"on":':
            in_events = True
            in_input_map = False
            continue
        if in_events and line and not line[0].isspace() and not line.lstrip().startswith("#"):
            in_events = False
            in_input_map = False
        if not in_events:
            continue
        if re.match(r"^  (workflow_dispatch|workflow_call):\s*(?:#.*)?$", line):
            in_input_map = False
            continue
        if re.match(r"^    inputs:\s*(?:#.*)?$", line):
            in_input_map = True
            continue
        if in_input_map:
            if line and not line[0].isspace():
                in_input_map = False
                continue
            match = re.match(r"^      ([A-Za-z_][A-Za-z0-9_-]*):(?:\s|$)", line)
            if match:
                names.add(match.group(1).replace("-", "_"))
    return names


def audit_workflows() -> list[str]:
    issues: list[str] = []
    workflows = sorted([*WORKFLOW_DIR.glob("*.yml"), *WORKFLOW_DIR.glob("*.yaml")])
    if not workflows:
        return ["No .yml/.yaml workflow files exist under .github/workflows."]

    filenames = {path.name for path in workflows}
    action_files = sorted((ROOT / ".github/actions").rglob("action.yml"))
    all_action_sources = [*workflows, *action_files]
    for path in workflows:
        text = path.read_text(encoding="utf-8")
        relative = path.relative_to(ROOT).as_posix()
        if not re.search(r"^name:\s*\S.*$", text, re.MULTILINE):
            issues.append(f"{relative}: first line must declare a non-empty top-level workflow name")
        if not re.search(r"^  workflow_dispatch:\s*(?:#.*)?$", text, re.MULTILINE):
            issues.append(f"{relative}: missing workflow_dispatch under on:")
        dispatch = event_block(text, "workflow_dispatch")
        push = event_block(text, "push")
        pull_request = event_block(text, "pull_request")
        if push and not re.search(r"^    branches: \['\*\*'\]$", push, re.MULTILINE):
            issues.append(f"{relative}: on.push must include branches: ['**'] when a push trigger exists")
        if pull_request and not re.search(r"^    branches: \['\*\*'\]$", pull_request, re.MULTILINE):
            issues.append(f"{relative}: on.pull_request must include branches: ['**'] when a pull_request trigger exists")
        for input_name in (*REQUIRED_DISPATCH_OPTIONS, "skip_tests", "bust_cache"):
            block = input_block(dispatch, input_name)
            if not block:
                issues.append(f"{relative}: workflow_dispatch is missing the shared {input_name} input")
                continue
            expected_type = "choice" if input_name in REQUIRED_DISPATCH_OPTIONS else "boolean"
            if not re.search(rf"^        type: {expected_type}\s*$", block, re.MULTILINE):
                issues.append(f"{relative}: workflow_dispatch.{input_name} must have type {expected_type}")
            expected_default = {"channel": "auto", "action_mode": "full-pipeline", "skip_tests": "false", "bust_cache": "false"}[input_name]
            default_match = re.search(r"^        default: (.*?)\s*$", block, re.MULTILINE)
            actual_default = default_match.group(1).strip("'\"") if default_match else None
            if actual_default != expected_default:
                issues.append(f"{relative}: workflow_dispatch.{input_name} default is {actual_default!r}, expected {expected_default!r}")
            if input_name in REQUIRED_DISPATCH_OPTIONS:
                option_match = re.search(r"^        options: \[(.*?)\]\s*$", block, re.MULTILINE)
                actual = [item.strip().strip("'\"") for item in option_match.group(1).split(",")] if option_match else []
                if actual != REQUIRED_DISPATCH_OPTIONS[input_name]:
                    issues.append(f"{relative}: workflow_dispatch.{input_name} options are {actual}, expected {REQUIRED_DISPATCH_OPTIONS[input_name]}")
        if not re.search(r"^concurrency:\s*\n  group: \$\{\{ github\.workflow \}\}-\$\{\{ github\.ref \}\}\s*\n  cancel-in-progress: true\s*$", text, re.MULTILINE):
            issues.append(f"{relative}: workflow-level ref concurrency/cancel-in-progress guard is missing")

        declared_inputs = trigger_input_names(text)
        for name in INPUT_REFERENCE.findall(text):
            if name not in declared_inputs:
                issues.append(f"{relative}: references inputs.{name}, which is not declared by workflow_dispatch/workflow_call")

        for action_path in LOCAL_ACTION.findall(text):
            target = ROOT / ".github/actions" / action_path
            if not target.exists():
                issues.append(f"{relative}: local action reference does not exist: .github/actions/{action_path}")

        for called_workflow in WORKFLOW_RUN.findall(text):
            if called_workflow not in filenames:
                issues.append(f"{relative}: gh workflow run references missing workflow file {called_workflow}")

    for path in all_action_sources:
        text = path.read_text(encoding="utf-8")
        relative = path.relative_to(ROOT).as_posix()
        for match in re.finditer(r"^\s*uses:\s*([^\s#]+)", text, re.MULTILINE):
            action = match.group(1)
            if action.startswith("./"):
                continue
            version = ACTION_REF.search(text[match.start():text.find("\n", match.start())])
            if not version:
                issues.append(f"{relative}: action reference is not pinned to a verified SHA and version comment: {action}")
                continue
            major = int(version.group(3))
            if major not in ALLOWED_ACTION_MAJORS:
                issues.append(f"{relative}: {action} uses unsupported action major v{major}; allowed majors are 2, 4, and 5")

    simulator_script = ROOT / "scripts/ci-simulator-test.sh"
    if not simulator_script.is_file() or not re.search(r"\"xcrun\",\s*\"simctl\",\s*\"list\",\s*\"devices\",\s*\"available\"", simulator_script.read_text(encoding="utf-8")):
        issues.append("scripts/ci-simulator-test.sh: dynamic simctl available-device discovery is missing")
    e2e = (WORKFLOW_DIR / "e2e-qa.yml").read_text(encoding="utf-8")
    if not re.search(r"paths-ignore:\s*\[(['\"]?)\*\*\.md\1,\s*(['\"]?)docs/\*\*\2\]", e2e):
        issues.append(".github/workflows/e2e-qa.yml: expected paths-ignore for **.md and docs/**")

    return issues


def main() -> int:
    issues = audit_workflows()
    if issues:
        for issue in issues:
            print(f"ERROR: {issue}")
        return 1
    count = len([*WORKFLOW_DIR.glob("*.yml"), *WORKFLOW_DIR.glob("*.yaml")])
    print(f"Workflow audit passed: {count} workflow files have manual dispatch, ref concurrency, and valid local references.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
