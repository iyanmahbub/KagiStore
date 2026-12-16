#!/usr/bin/env python3
"""Audit the consolidated workflow automation contract without dependencies."""
from __future__ import annotations

import json
import plistlib
import re
from urllib.parse import urlsplit
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
WORKFLOW_DIR = ROOT / ".github/workflows"
ACTION_DIR = ROOT / ".github/actions"
LOCAL_ACTION = re.compile(r"^\s*uses:\s*\./\.github/actions/([^\s#]+)", re.MULTILINE)
INPUT_REFERENCE = re.compile(r"\binputs\.([A-Za-z_][A-Za-z0-9_]*)\b")
WORKFLOW_RUN = re.compile(r"\bgh\s+workflow\s+run\s+([A-Za-z0-9_.-]+\.ya?ml)\b")
ACTION_REF = re.compile(r"^\s*uses:\s*([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*)@([0-9a-f]{40})\s+#\s*v(\d+)(?:\.\d+(?:\.\d+)?)?\s*$", re.MULTILINE)
ALLOWED_ACTION_MAJORS = {2, 4, 5, 6, 7, 8}
WORKFLOW_NAMES = {
    "issueops-and-repair.yml": "IssueOps & CI Repair",
    "kagistore-ci.yml": "KagiStore CI",
    "maintenance.yml": "Scheduled Maintenance",
    "nightly-beta.yml": "Nightly & Beta Release",
    "pr-automation.yml": "PR & Dependabot Auto-Merge",
    "qa-and-monitors.yml": "E2E QA & Anisette Monitor",
    "quick-ipa.yml": "Quick unsigned arm64 IPA",
    "stable-release.yml": "Stable Release",
}
REQUIRED_JOBS = {
    "kagistore-ci.yml": {"detect-changes", "preflight-hygiene", "core-test", "simulator-test", "build-ipa", "docs-site"},
    "nightly-beta.yml": {"unsupported-dispatch-mode", "release"},
    "stable-release.yml": {"unsupported-dispatch-mode", "release"},
    "qa-and-monitors.yml": {"simulator-e2e", "visual-gallery", "check-endpoints", "publish-site"},
    "pr-automation.yml": {"merge", "manual-dispatch-help", "automerge"},
    "issueops-and-repair.yml": {"manual-dispatch-help", "issue-command", "manual-mode-guard", "commit-hygiene", "repair-and-resume"},
    "maintenance.yml": {"prune-artifacts"},
    "quick-ipa.yml": {"build-ipa"},
}
CHANNEL_OPTIONS = ["auto", "test", "dev", "nightly", "beta", "rc", "stable"]
ACTION_MODE_OPTIONS = ["full-pipeline", "test-only", "build-ipa-only", "deploy-site-only"]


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
    """Collect dispatch/call input names from their YAML indentation."""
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


def job_block(text: str, job_name: str) -> str:
    lines = text.splitlines()
    start = next((i for i, line in enumerate(lines) if line == f"  {job_name}:"), None)
    if start is None:
        return ""
    end = next((i for i in range(start + 1, len(lines)) if re.match(r"^  [A-Za-z_][A-Za-z0-9_-]*:", lines[i])), len(lines))
    return "\n".join(lines[start:end])


def project_target_block(text: str, target_name: str) -> str:
    """Return one target mapping from the top-level XcodeGen targets section."""
    lines = text.splitlines()
    section_start = next((i for i, line in enumerate(lines) if line == "targets:"), None)
    if section_start is None:
        return ""
    section_end = next(
        (i for i in range(section_start + 1, len(lines)) if lines[i] and not lines[i][0].isspace()),
        len(lines),
    )
    section = lines[section_start + 1 : section_end]
    start = next((i for i, line in enumerate(section) if line == f"  {target_name}:"), None)
    if start is None:
        return ""
    end = next(
        (i for i in range(start + 1, len(section)) if re.match(r"^  [A-Za-z_][A-Za-z0-9_-]*:", section[i])),
        len(section),
    )
    return "\n".join(section[start:end])


def audit_workflows() -> list[str]:
    issues: list[str] = []
    workflows = sorted([*WORKFLOW_DIR.glob("*.yml"), *WORKFLOW_DIR.glob("*.yaml")])
    actual_names = {path.name for path in workflows}
    expected_names = set(WORKFLOW_NAMES)
    if actual_names != expected_names:
        issues.append(f"workflow inventory mismatch: expected {sorted(expected_names)}, found {sorted(actual_names)}")

    filenames = actual_names
    action_files = sorted((ROOT / ".github/actions").rglob("action.yml"))
    all_action_sources = [*workflows, *action_files]
    for path in workflows:
        text = path.read_text(encoding="utf-8")
        relative = path.relative_to(ROOT).as_posix()
        expected_name = WORKFLOW_NAMES.get(path.name)
        if not re.search(r"^name:\s*\S.*$", text, re.MULTILINE):
            issues.append(f"{relative}: first line must declare a non-empty top-level workflow name")
        elif expected_name and text.splitlines()[0] != f"name: {expected_name}":
            issues.append(f"{relative}: display name should be {expected_name!r}")
        if not re.search(r"^  workflow_dispatch:\s*(?:#.*)?$", text, re.MULTILINE):
            issues.append(f"{relative}: missing workflow_dispatch under on:")
        dispatch = event_block(text, "workflow_dispatch")
        for event_name in ("push", "pull_request", "pull_request_target"):
            event = event_block(text, event_name)
            if not event:
                continue
            if event_name == "push" and path.name in {"nightly-beta.yml", "stable-release.yml"}:
                if re.search(r"^    branches:", event, re.MULTILINE):
                    issues.append(f"{relative}: release workflows must not trigger on branch pushes")
                if not re.search(r"^    tags: \[.+\]$", event, re.MULTILINE):
                    issues.append(f"{relative}: release workflows must retain tag push filters")
            elif not re.search(r"^    branches: \['\*\*'\]$", event, re.MULTILINE):
                issues.append(f"{relative}: on.{event_name} must include branches: ['**']")

        choice_inputs = [("channel", CHANNEL_OPTIONS)]
        if path.name != "quick-ipa.yml":
            choice_inputs.append(("action_mode", ACTION_MODE_OPTIONS))
        for input_name, options in choice_inputs:
            block = input_block(dispatch, input_name)
            if not block:
                issues.append(f"{relative}: workflow_dispatch is missing {input_name}")
                continue
            if not re.search(r"^        type: choice\s*$", block, re.MULTILINE):
                issues.append(f"{relative}: workflow_dispatch.{input_name} must be a choice dropdown")
            option_match = re.search(r"^        options: \[(.*?)\]\s*$", block, re.MULTILINE)
            actual = [item.strip().strip("'\"") for item in option_match.group(1).split(",")] if option_match else []
            if actual != options:
                issues.append(f"{relative}: workflow_dispatch.{input_name} options are {actual}, expected {options}")
        boolean_inputs = ["bust_cache"]
        if path.name != "quick-ipa.yml":
            boolean_inputs.append("skip_tests")
        for input_name in boolean_inputs:
            block = input_block(dispatch, input_name)
            if not block:
                issues.append(f"{relative}: workflow_dispatch is missing {input_name}")
                continue
            if not re.search(r"^        type: boolean\s*$", block, re.MULTILINE):
                issues.append(f"{relative}: workflow_dispatch.{input_name} must be boolean")
            if not re.search(r"^        default: false\s*$", block, re.MULTILINE):
                issues.append(f"{relative}: workflow_dispatch.{input_name} must default to false")

        if not re.search(r"^concurrency:\s*\n  group: \$\{\{ github\.workflow \}\}-.+\n  cancel-in-progress: true\s*$", text, re.MULTILINE):
            issues.append(f"{relative}: workflow-level ref concurrency/cancel-in-progress guard is missing")
        # Use job-block lookup for stable validation instead of relying on ordering.
        missing_jobs = {name for name in REQUIRED_JOBS.get(path.name, set()) if not job_block(text, name)}
        if missing_jobs:
            issues.append(f"{relative}: required migrated jobs are missing: {sorted(missing_jobs)}")

        declared_inputs = trigger_input_names(text)
        for name in INPUT_REFERENCE.findall(text):
            if name not in declared_inputs:
                issues.append(f"{relative}: references inputs.{name}, which is not declared by workflow_dispatch/workflow_call")
        for action_path in LOCAL_ACTION.findall(text):
            if not (ROOT / ".github/actions" / action_path).exists():
                issues.append(f"{relative}: local action reference does not exist: .github/actions/{action_path}")
        for called_workflow in WORKFLOW_RUN.findall(text):
            if called_workflow not in filenames:
                issues.append(f"{relative}: gh workflow run references missing workflow file {called_workflow}")

    ci_path = WORKFLOW_DIR / "kagistore-ci.yml"
    if ci_path.is_file():
        ci = ci_path.read_text(encoding="utf-8")
        jobs_section = ci.split("jobs:\n", 1)[-1]
        job_names = re.findall(r"^  ([A-Za-z0-9_-]+):\s*$", jobs_section, re.MULTILINE)
        expected_jobs = {"detect-changes", "preflight-hygiene", "core-test", "simulator-test", "build-ipa", "docs-site"}
        if set(job_names) != expected_jobs:
            issues.append(f".github/workflows/kagistore-ci.yml: expected {sorted(expected_jobs)}, found {job_names}")

        hygiene = job_block(ci, "preflight-hygiene")
        if not re.search(r"^    runs-on: ubuntu-latest\s*$", hygiene, re.MULTILINE):
            issues.append(".github/workflows/kagistore-ci.yml: preflight-hygiene must run on ubuntu-latest")
        for fragment in (
            "scripts/commit-hygiene.py", "scripts/ci-preflight.py --fix", "outputs.build_sha",
            "outputs.superseded", "git push --force-with-lease", "gh workflow run kagistore-ci.yml",
        ):
            if fragment not in hygiene:
                issues.append(f".github/workflows/kagistore-ci.yml: preflight-hygiene is missing {fragment!r}")

        mac_jobs = {name: job_block(ci, name) for name in ("core-test", "simulator-test", "build-ipa")}
        expected_needs = {
            "core-test": r"^    needs: \[detect-changes, preflight-hygiene\]$",
            "simulator-test": r"^    needs: \[detect-changes, preflight-hygiene, core-test\]$",
            "build-ipa": r"^    needs: \[detect-changes, preflight-hygiene, core-test\]$",
        }
        for name, block in mac_jobs.items():
            if "runs-on: ${{ github.event_name == 'workflow_dispatch' && inputs.runner_label || 'xcode-27' }}" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must use the configured Xcode 27 runner by default")
            if not re.search(expected_needs[name], block, re.MULTILINE):
                issues.append(f".github/workflows/kagistore-ci.yml: {name} has incorrect job dependencies")
            if "uses: ./.github/actions/prepare-macos-build" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must use the shared macOS prepare action")
            if "save-cache: 'false'" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must save its job-scoped cache after building")
            if "needs.preflight-hygiene.outputs.build_sha" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must check out the clean preflight commit")
            if "needs.preflight-hygiene.outputs.superseded != 'true'" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must skip the superseded preflight run")
        cache_prefixes = {"core-test": "kagistore-core-", "simulator-test": "kagistore-sim-", "build-ipa": "kagistore-ipa-"}
        for name, prefix in cache_prefixes.items():
            if f"cache-key: {prefix}" not in mac_jobs[name] or f"key: {prefix}" not in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must use its isolated {prefix} cache key")
            cache_lines = [line for line in mac_jobs[name].splitlines() if prefix in line]
            if not cache_lines or any("env.MACOS_RUNNER_LABEL" not in line for line in cache_lines):
                issues.append(f".github/workflows/kagistore-ci.yml: {name} cache and restore keys must be scoped to the selected macOS runner")

        required_fragments = {
            "simulator-test": ["scripts/ci-simulator-test.sh", "scripts/generate-icons.sh"],
            "build-ipa": [
                "xcodebuild archive -quiet", "-parallelizeTargets", "COMPILER_INDEX_STORE_ENABLE=NO",
                "scripts/ci-annotate-log-tail.sh", "CODE_SIGNING_ALLOWED=NO", "ARCHS=arm64", "scripts/package-ipa.sh",
                "scripts/ci-verify-ipa.sh", "actions/upload-artifact@",
            ],
        }
        for name, fragments in required_fragments.items():
            missing = [fragment for fragment in fragments if fragment not in mac_jobs[name]]
            if missing:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} is missing required steps/flags: {missing}")
        core_test_job = mac_jobs["core-test"]
        if "test_args=(--package-path KagiStoreCore" not in core_test_job or "swift test \"${test_args[@]}\"" not in core_test_job:
            issues.append(".github/workflows/kagistore-ci.yml: core-test must run SwiftPM tests for KagiStoreCore")
        for name in ("core-test", "build-ipa"):
            if "docs_only != 'true'" in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must enforce required checks on docs-only pushes/PRs")
        for name in ("core-test", "simulator-test"):
            if "inputs.action_mode" not in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must honor the dispatch mode")
        if "inputs.skip_tests" not in mac_jobs["simulator-test"]:
            issues.append(".github/workflows/kagistore-ci.yml: simulator-test must honor the test-skip input")
        build_gate = mac_jobs["build-ipa"]
        if (
            "inputs.action_mode" not in build_gate
            or "needs.core-test.result == 'success'" not in build_gate
            or "needs.simulator-test" in build_gate
        ):
            issues.append(".github/workflows/kagistore-ci.yml: build-ipa must retain its Core-test gate and remain independent of simulator tests")
        for required_guard in ("bash -n scripts/*.sh .githooks/*", "python3 scripts/ci_workflow_audit.py", "swiftlint lint --strict"):
            if required_guard not in build_gate:
                issues.append(f".github/workflows/kagistore-ci.yml: build-ipa is missing guard {required_guard!r}")
        if "swift test" not in core_test_job or "--package-path KagiStoreCore" not in core_test_job:
            issues.append(".github/workflows/kagistore-ci.yml: Core package tests must be enforced")
        for name, block in mac_jobs.items():
            cache_lines = [line for line in block.splitlines() if "cache-key:" in line or re.match(r"^\s+key:", line)]
            if not cache_lines or any("github.run_id" in line or "github.run_attempt" in line for line in cache_lines):
                issues.append(f".github/workflows/kagistore-ci.yml: {name} cache keys must be stable across repeated runs")
            if not all("hashFiles(" in line for line in cache_lines):
                issues.append(f".github/workflows/kagistore-ci.yml: {name} cache keys must be derived from lockfile/config hashes")
        detect_job = job_block(ci, "detect-changes")
        if "fetch-depth: 0" not in detect_job or "git rev-list --count HEAD" not in detect_job or "ui_changed" not in detect_job:
            issues.append(".github/workflows/kagistore-ci.yml: detect-changes must compute build_number and ui_changed once from full history")
        if "fetch-depth: 1" not in "\n".join(mac_jobs.values()):
            issues.append(".github/workflows/kagistore-ci.yml: macOS job checkouts must use shallow fetch-depth: 1")
        for name in ("simulator-test", "build-ipa"):
            if "/opt/homebrew/opt/xcodegen" not in mac_jobs[name] or "/opt/homebrew/opt/swiftlint" not in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must cache Homebrew XcodeGen and SwiftLint opt paths")
        if "scripts/ci-preboot-simulator.sh" not in mac_jobs["simulator-test"]:
            issues.append(".github/workflows/kagistore-ci.yml: simulator-test must pre-boot an iPhone simulator before compilation")
        sim_gate = mac_jobs["simulator-test"]
        for fragment in ("github.event_name == 'workflow_dispatch'", "github.event_name == 'push'", "inputs.skip_tests != true"):
            if fragment not in sim_gate:
                issues.append(f".github/workflows/kagistore-ci.yml: simulator-test is missing its event/test-skip gate {fragment!r}")
        if "action_mode == 'test-only'" not in sim_gate:
            issues.append(".github/workflows/kagistore-ci.yml: simulator-test must honor manual test-only mode")
        if "needs.detect-changes.outputs.build_number" not in mac_jobs["build-ipa"]:
            issues.append(".github/workflows/kagistore-ci.yml: build-ipa must reuse the detected build number")
        duplicate_build_steps = (
            "make lint", "scripts/ci-preflight.py", "scripts/ci-preboot-simulator.sh",
            "scripts/ci-preipa-launch-smoke.sh", "Upload pre-IPA simulator crash reports",
        )
        if any(fragment in build_gate for fragment in duplicate_build_steps):
            issues.append(".github/workflows/kagistore-ci.yml: build-ipa must not duplicate parallel test or simulator checks")
        if "default: test" not in input_block(event_block(ci, "workflow_dispatch"), "channel"):
            issues.append(".github/workflows/kagistore-ci.yml: manual and push builds must default to the Test channel")
        if "KagiStore-${{ steps.channel.outputs.label }}-Build-${{ github.run_number }}.ipa" not in ci:
            issues.append(".github/workflows/kagistore-ci.yml: IPA artifact must include channel and run number in its .ipa name")
        if "docs_only" not in job_block(ci, "detect-changes") or "scripts/verify-website.py" not in job_block(ci, "docs-site"):
            issues.append(".github/workflows/kagistore-ci.yml: docs-only detection and fast website validation are required")
        simulator_script = ROOT / "scripts/ci-simulator-test.sh"
        simulator_text = simulator_script.read_text(encoding="utf-8") if simulator_script.is_file() else ""
        if "-parallelizeTargets" not in simulator_text or "COMPILER_INDEX_STORE_ENABLE=NO" not in simulator_text:
            issues.append("scripts/ci-simulator-test.sh: simulator xcodebuild must disable indexing and parallelize targets")
        for launch_fragment in ("simctl launch --console-pty booted", "sleep 8", "/bin/ps -p", "kagistore-crash-reports"):
            if launch_fragment not in simulator_text:
                issues.append(f"scripts/ci-simulator-test.sh: live launch gate is missing {launch_fragment!r}")
    for name in ("kagistore-ci.yml", "nightly-beta.yml", "stable-release.yml", "qa-and-monitors.yml"):
        path = WORKFLOW_DIR / name
        if path.is_file() and "actions/cache" not in path.read_text(encoding="utf-8"):
            issues.append(f".github/workflows/{name}: expected checkpoint cache actions")

    nightly = WORKFLOW_DIR / "nightly-beta.yml"
    stable = WORKFLOW_DIR / "stable-release.yml"
    for name, path in (("nightly-beta.yml", nightly), ("stable-release.yml", stable)):
        if path.is_file():
            release_text = path.read_text(encoding="utf-8")
            push = event_block(release_text, "push")
            if "branches:" in push:
                issues.append(f".github/workflows/{name}: branch push filters are not allowed")
            if not event_block(release_text, "workflow_dispatch"):
                issues.append(f".github/workflows/{name}: manual dispatch trigger is required")
            if "github.run_id" in push or "github.run_attempt" in push:
                issues.append(f".github/workflows/{name}: release cache keys must not be run-specific")
            if "github.repository" not in release_text or "github.repository_owner" not in release_text:
                issues.append(f".github/workflows/{name}: repository and owner must come from GitHub context")
            if re.search(r"github\.run_(?:id|attempt)", release_text):
                issues.append(f".github/workflows/{name}: cache keys must not contain run id/attempt suffixes")
    if nightly.is_file() and not re.search(r"^    tags: \[.*(?:nightly|beta|rc).*$", event_block(nightly.read_text(encoding="utf-8"), "push"), re.MULTILINE):
        issues.append(".github/workflows/nightly-beta.yml: prerelease tag filters are missing")
    if stable.is_file() and not re.search(r"^    tags: \['v\*\.\*\.\*'\]$", event_block(stable.read_text(encoding="utf-8"), "push"), re.MULTILINE):
        issues.append(".github/workflows/stable-release.yml: stable v* tag filter is missing")

    qa = WORKFLOW_DIR / "qa-and-monitors.yml"
    if qa.is_file():
        qa_text = qa.read_text(encoding="utf-8")
        if event_block(qa_text, "push"):
            issues.append(".github/workflows/qa-and-monitors.yml: push must not trigger simulator E2E")
        if not event_block(qa_text, "schedule") or not event_block(qa_text, "workflow_dispatch"):
            issues.append(".github/workflows/qa-and-monitors.yml: schedule and manual dispatch triggers are required")
        e2e = job_block(qa_text, "simulator-e2e")
        if "github.event_name == 'schedule'" not in e2e or "github.event_name == 'workflow_dispatch'" not in e2e:
            issues.append(".github/workflows/qa-and-monitors.yml: simulator E2E must run only on schedule or manual dispatch")
        cache_lines = [line for line in qa_text.splitlines() if "cache-key:" in line or re.match(r"^\s+key:", line)]
        if any(re.search(r"github\.run_(?:id|attempt)", line) for line in cache_lines):
            issues.append(".github/workflows/qa-and-monitors.yml: cache keys must not contain run id/attempt suffixes")

    for name in WORKFLOW_NAMES:
        workflow_path = WORKFLOW_DIR / name
        if workflow_path.is_file():
            workflow_text = workflow_path.read_text(encoding="utf-8")
            if re.search(r"iyanmahbub/KagiStore|iyanmahbub\.github\.io", workflow_text, re.IGNORECASE):
                issues.append(f".github/workflows/{name}: hard-coded repository identity must use GitHub context")
            if "[skip ci]" in workflow_text:
                issues.append(f".github/workflows/{name}: automated commits must not use commit-message footers")

    pinned_actions = {
        "actions/checkout": "3d3c42e5aac5ba805825da76410c181273ba90b1",
        "actions/cache/restore": "55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
        "actions/cache/save": "55cc8345863c7cc4c66a329aec7e433d2d1c52a9",
        "actions/upload-artifact": "cf430e030ddbb5b0abf93d22962f4752f3646cd9",
        "actions/download-artifact": "9000827ccba6bdab643e8b6fd33ac0654aef8333",
        "actions/configure-pages": "45bfe0192ca1faeb007ade9deae92b16b8254a0d",
        "actions/deploy-pages": "368f82528645a54fb793d4d04e342629a3f51346",
        "actions/upload-pages-artifact": "fc324d3547104276b827a68afc52ff2a11cc49c9",
    }
    for action, sha in pinned_actions.items():
        for path in [*WORKFLOW_DIR.glob("*.yml"), *WORKFLOW_DIR.glob("*.yaml"), *ACTION_DIR.glob("*/action.yml")]:
            text = path.read_text(encoding="utf-8")
            if re.search(rf"uses: {re.escape(action)}@(?!(?:{sha})\b)", text):
                issues.append(f"{path.relative_to(ROOT)}: {action} must use the current Node 24-compatible pinned SHA {sha}")

    repair = WORKFLOW_DIR / "issueops-and-repair.yml"
    if repair.is_file():
        repair_text = repair.read_text(encoding="utf-8")
        repair_job = job_block(repair_text, "repair-and-resume")
        if not re.search(r"workflows:\s*\['KagiStore CI'\]", event_block(repair_text, "workflow_run")):
            issues.append(".github/workflows/issueops-and-repair.yml: workflow_run must target KagiStore CI")
        if "issues: write" not in repair_job or "gh issue create" not in repair_job or "gh issue edit" not in repair_job or "ci-failure" not in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: repeated signatures must open or update a ci-failure issue")
        if "diagnostic_snippet" not in repair_job or "Failing job" not in repair_job or "HEAD_SHA" not in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: failure issue must include commit, job, and diagnostic excerpt")
        if "head_branch != 'main'" in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: repair must not exclude the main branch")
        if "Co-authored-by:" in repair_job or "[skip ci]" in repair_job or "git commit -m \"fix(ci): repair failed build\"" not in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: automated commits must not add bodies, trailers, or bot footers")
        if "fix(ci): repair failed build" not in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: repair commits need a concise Conventional Commit subject")
        hygiene = job_block(repair_text, "commit-hygiene")
        for fragment in ("head_branch != 'main'", "scripts/commit-hygiene.py", "--force-with-lease", "gh workflow run kagistore-ci.yml"):
            if fragment not in hygiene:
                issues.append(f".github/workflows/issueops-and-repair.yml: commit hygiene is missing {fragment!r}")
        if "needs: commit-hygiene" not in repair_text or "always()" not in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: repair must wait for hygiene without blocking unrelated events")
        if "actions: write" not in hygiene or "git push" not in hygiene or "head_repository.full_name == github.repository" not in hygiene:
            issues.append(".github/workflows/issueops-and-repair.yml: hygiene pushes must be scoped to same-repository branches with workflow-dispatch permission")
        if "actions: write" not in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: repair needs workflow-dispatch permission to resume CI")
        if not re.search(r"^    runs-on: ubuntu-latest\s*$", repair_job, re.MULTILINE):
            issues.append(".github/workflows/issueops-and-repair.yml: repair-and-resume must run on ubuntu-latest")
        for fragment in ("python3 scripts/ci-preflight.py --fix", "python3 scripts/ci-autofix.py build_error.log"):
            if fragment not in repair_job:
                issues.append(f".github/workflows/issueops-and-repair.yml: repair is missing {fragment!r}")
        if "brew install" in repair_job:
            issues.append(".github/workflows/issueops-and-repair.yml: Ubuntu repair must not install Homebrew tools")
        autofix_script = ROOT / "scripts/ci-autofix.py"
        autofix_text = autofix_script.read_text(encoding="utf-8") if autofix_script.is_file() else ""
        if "REPAIR_MARKER_SUBJECT" not in autofix_text or "repair_marker_is_current_head" not in autofix_text:
            issues.append("scripts/ci-autofix.py: repeated repair commits must stop a second autofix pass")
        early_guard = repair_job.find("Stop repeated repair before downloading artifacts")
        artifact_download = repair_job.find("Download simulator launch crash reports")
        repeat_guard = repair_job.find("previous_subject=")
        repair_worktree = repair_job.find("git worktree add")
        autofix = repair_job.find("scripts/ci-autofix.py build_error.log")
        if early_guard < 0 or artifact_download < 0 or not early_guard < artifact_download:
            issues.append(".github/workflows/issueops-and-repair.yml: repeated-repair guard must precede artifact downloads")
        if repeat_guard < 0 or repair_worktree < 0 or autofix < 0 or not repeat_guard < repair_worktree < autofix:
            issues.append(".github/workflows/issueops-and-repair.yml: repeated-repair guard must stop before worktree/autofix")
    for name in ("nightly-beta.yml", "stable-release.yml"):
        release_text = (WORKFLOW_DIR / name).read_text(encoding="utf-8")
        canary = job_block(release_text, "release")
        for fragment in ("curl -fsSLI", "app-repo.json", "checksums.json", "releases/download/$TAG/$ARTIFACT"):
            if fragment not in canary:
                issues.append(f".github/workflows/{name}: post-release canary is missing {fragment!r}")

    simulator_script = ROOT / "scripts/ci-simulator-test.sh"
    if not simulator_script.is_file() or not re.search(r"\"xcrun\",\s*\"simctl\",\s*\"list\",\s*\"devices\",\s*\"available\"", simulator_script.read_text(encoding="utf-8")):
        issues.append("scripts/ci-simulator-test.sh: dynamic simctl available-device discovery is missing")
    build_gate = job_block((WORKFLOW_DIR / "kagistore-ci.yml").read_text(encoding="utf-8"), "build-ipa")
    for fragment in ("scripts/ci-preipa-launch-smoke.sh", "scripts/ci-preboot-simulator.sh", "make lint", "scripts/ci-preflight.py"):
        if fragment in build_gate:
            issues.append(f".github/workflows/kagistore-ci.yml: pure build-ipa job must not contain {fragment!r}")

    brand_path = ROOT / "config/Brand.xcconfig"
    brand_values = {}
    if brand_path.is_file():
        for line in brand_path.read_text(encoding="utf-8").splitlines():
            if "=" in line and not line.lstrip().startswith("#"):
                key, value = line.split("=", 1)
                brand_values[key.strip()] = value.strip().strip('"')
    for key in ("APP_BASE_DISPLAY_NAME", "BASE_BUNDLE_ID", "URL_SCHEME", "APP_REPOSITORY_URL", "APP_REPOSITORY_FEED_URL"):
        if not brand_values.get(key):
            issues.append(f"config/Brand.xcconfig: missing required identity setting {key}")
    repository_url = brand_values.get("APP_REPOSITORY_URL", "")
    parts = urlsplit(repository_url)
    if parts.scheme != "https" or parts.hostname != "github.com" or len([p for p in parts.path.split("/") if p]) != 2:
        issues.append("config/Brand.xcconfig: APP_REPOSITORY_URL must identify an HTTPS GitHub repository")
    else:
        owner, repository = [p for p in parts.path.split("/") if p]
        site_config = ROOT / "docs/website/site-config.json"
        if site_config.is_file():
            try:
                configured = json.loads(site_config.read_text(encoding="utf-8")).get("repositoryURL")
                if configured != repository_url:
                    issues.append("docs/website/site-config.json: repositoryURL must match APP_REPOSITORY_URL")
            except (OSError, json.JSONDecodeError, AttributeError):
                issues.append("docs/website/site-config.json: expected valid repository URL JSON")
        checksums = ROOT / "docs/website/checksums.json"
        if checksums.is_file():
            try:
                configured = json.loads(checksums.read_text(encoding="utf-8")).get("repository")
                if configured != f"{owner}/{repository}":
                    issues.append("docs/website/checksums.json: repository must match APP_REPOSITORY_URL")
            except (OSError, json.JSONDecodeError, AttributeError):
                issues.append("docs/website/checksums.json: expected valid repository metadata JSON")
    for relative in ("KagiStore/Features/Settings/SettingsView.swift", "KagiStoreCore/Sources/Native/Swift/AppleID/AnisetteGenerator.swift"):
        path = ROOT / relative
        if path.is_file() and re.search(r"https://(?:github\.com|[A-Za-z0-9-]+\.github\.io)/", path.read_text(encoding="utf-8")):
            issues.append(f"{relative}: repository URLs must resolve from the app's Brand.xcconfig-backed Info.plist")
    project = ROOT / "project.yml"
    if project.is_file():
        project_text = project.read_text(encoding="utf-8")
        if re.search(r"^\s*bundleIdPrefix:\s*com\.", project_text, re.MULTILINE):
            issues.append("project.yml: bundle identity must flow from config/Brand.xcconfig")
        app_targets = {
            "KagiStore": ("$(APP_BUNDLE_ID)", "KagiStore/Resources/KagiStore.entitlements"),
            "KagiStoreWidgets": ("$(APP_BUNDLE_ID).widgets", "KagiStoreWidgets/KagiStoreWidgets.entitlements"),
            "KagiStoreShare": ("$(APP_BUNDLE_ID).share", "KagiStoreShare/KagiStoreShare.entitlements"),
        }
        for name, (bundle_id, entitlements) in app_targets.items():
            target = project_target_block(project_text, name)
            if f"PRODUCT_BUNDLE_IDENTIFIER: {bundle_id}" not in target or f"CODE_SIGN_ENTITLEMENTS: {entitlements}" not in target:
                issues.append(f"project.yml: {name} bundle ID and entitlements must remain channel-configured")
            if "ENABLE_TESTING_SEARCH_PATHS: NO" not in target or "ENABLE_TESTABILITY: NO" not in target:
                issues.append(f"project.yml: {name} must not use test-runner search paths or testability")
            if "-enable-testing" in target:
                issues.append(f"project.yml: -enable-testing must never be passed to {name}")
        for name in ("KagiStoreUnitTests", "KagiStoreUITests"):
            target = project_target_block(project_text, name)
            test_config = re.search(r"(?ms)^      configs:\n        Test:\n(.*?)(?=^      [A-Za-z_][A-Za-z0-9_-]*:|\Z)", target)
            if not test_config or "ENABLE_TESTING_SEARCH_PATHS: YES" not in test_config.group(1) or "ENABLE_TESTABILITY: YES" not in test_config.group(1):
                issues.append(f"project.yml: {name} must be the only target class with Test testability enabled")
        test_xcconfig = ROOT / "config/Test.xcconfig"
        test_config_text = test_xcconfig.read_text(encoding="utf-8") if test_xcconfig.is_file() else ""
        if "APP_DISPLAY_NAME = $(APP_BASE_DISPLAY_NAME) Test" not in test_config_text or "APP_BUNDLE_ID = $(BASE_BUNDLE_ID).test" not in test_config_text:
            issues.append("config/Test.xcconfig: Test channel display name and side-by-side bundle ID must remain distinct")
        if "ENABLE_TESTING_SEARCH_PATHS = NO" not in test_config_text or "ENABLE_TESTABILITY = NO" not in test_config_text:
            issues.append("config/Test.xcconfig: test-runner search paths and testability must default off")
        info = ROOT / "KagiStore/Resources/Info.plist"
        if info.is_file() and "<string>$(PRODUCT_BUNDLE_IDENTIFIER)</string>" not in info.read_text(encoding="utf-8"):
            issues.append("KagiStore/Resources/Info.plist: CFBundleIdentifier must follow PRODUCT_BUNDLE_IDENTIFIER")
        for relative in (
            "KagiStore/Resources/KagiStore.entitlements",
            "KagiStoreWidgets/KagiStoreWidgets.entitlements",
            "KagiStoreShare/KagiStoreShare.entitlements",
        ):
            path = ROOT / relative
            if not path.is_file() or "$(APP_GROUP_IDENTIFIER)" not in path.read_text(encoding="utf-8"):
                issues.append(f"{relative}: app and embedded extensions must share the channel-configured App Group")
        test_entitlements = {
            "KagiStore": "KagiStore/Resources/KagiStore-Test.entitlements",
            "KagiStoreWidgets": "KagiStoreWidgets/KagiStoreWidgets-Test.entitlements",
            "KagiStoreShare": "KagiStoreShare/KagiStoreShare-Test.entitlements",
        }
        for name, entitlement_path in test_entitlements.items():
            target = project_target_block(project_text, name)
            test_config = re.search(
                r"(?ms)^      configs:\n        Test:\n(.*?)(?=^      [A-Za-z_][A-Za-z0-9_-]*:|\Z)",
                target,
            )
            if not test_config or f"CODE_SIGN_ENTITLEMENTS: {entitlement_path}" not in test_config.group(1):
                issues.append(f"project.yml: {name} Test config must use its entitlement-free Test plist")
            elif (
                "ENABLE_TESTING_SEARCH_PATHS: NO" not in test_config.group(1)
                or ("ENABLE_TESTABILITY: YES" if name == "KagiStore" else "ENABLE_TESTABILITY: NO") not in test_config.group(1)
                or "-enable-testing" in test_config.group(1)
            ):
                issues.append(f"project.yml: {name} Test config has incorrect testability or test-runner settings")
            path = ROOT / entitlement_path
            try:
                entitlements = plistlib.loads(path.read_bytes())
            except (OSError, plistlib.InvalidFileException):
                issues.append(f"{entitlement_path}: Test entitlements must be a valid plist")
                continue
            if entitlements:
                issues.append(f"{entitlement_path}: Test IPA must not request restricted entitlements")
        if not re.search(r"(?m)^APP_GROUP_IDENTIFIER\s*=\s*$", test_config_text):
            issues.append("config/Test.xcconfig: Test IPA must not advertise an unprovisioned App Group")
    verifier = ROOT / "scripts/ci-verify-ipa.sh"
    if verifier.is_file():
        verifier_text = verifier.read_text(encoding="utf-8")
        for fragment in ("otool -L", "XCTest", "Testing", "$app/PlugIns", "AppGroupIdentifier"):
            if fragment not in verifier_text:
                issues.append(f"scripts/ci-verify-ipa.sh: IPA guard is missing {fragment!r}")
    return issues


def main() -> int:
    issues = audit_workflows()
    if issues:
        for issue in issues:
            print(f"ERROR: {issue}")
        return 1
    print("Workflow audit passed: all workflows retain safe dispatch paths, required test and archive gates, stable caches, tag-only releases, and guarded commit hygiene.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
