#!/usr/bin/env python3
"""Audit the consolidated seven-workflow automation contract without dependencies."""
from __future__ import annotations

import re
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
    "stable-release.yml": "Stable Release",
}
REQUIRED_JOBS = {
    "kagistore-ci.yml": {"detect-changes", "core-test", "simulator-test", "build-ipa", "docs-site"},
    "nightly-beta.yml": {"unsupported-dispatch-mode", "branch-push-notice", "release"},
    "stable-release.yml": {"unsupported-dispatch-mode", "branch-push-notice", "release"},
    "qa-and-monitors.yml": {"simulator-e2e", "visual-gallery", "check-endpoints", "publish-site"},
    "pr-automation.yml": {"merge", "manual-dispatch-help", "automerge"},
    "issueops-and-repair.yml": {"manual-dispatch-help", "issue-command", "manual-mode-guard", "repair-and-resume"},
    "maintenance.yml": {"prune-artifacts"},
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
            if event and not re.search(r"^    branches: \['\*\*'\]$", event, re.MULTILINE):
                issues.append(f"{relative}: on.{event_name} must include branches: ['**']")

        for input_name, options in (("channel", CHANNEL_OPTIONS), ("action_mode", ACTION_MODE_OPTIONS)):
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
        for input_name in ("skip_tests", "bust_cache"):
            block = input_block(dispatch, input_name)
            if not block:
                issues.append(f"{relative}: workflow_dispatch is missing {input_name}")
                continue
            if not re.search(r"^        type: boolean\s*$", block, re.MULTILINE):
                issues.append(f"{relative}: workflow_dispatch.{input_name} must be boolean")
            if not re.search(r"^        default: false\s*$", block, re.MULTILINE):
                issues.append(f"{relative}: workflow_dispatch.{input_name} must default to false")

        if not re.search(r"^concurrency:\s*\n  group: \$\{\{ github\.workflow \}\}-\$\{\{ github\.ref \}\}\s*\n  cancel-in-progress: true\s*$", text, re.MULTILINE):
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
        expected_jobs = {"detect-changes", "core-test", "simulator-test", "build-ipa", "docs-site"}
        if set(job_names) != expected_jobs:
            issues.append(f".github/workflows/kagistore-ci.yml: expected {sorted(expected_jobs)}, found {job_names}")

        mac_jobs = {name: job_block(ci, name) for name in ("core-test", "simulator-test", "build-ipa")}
        for name, block in mac_jobs.items():
            if not re.search(r"^    runs-on: macos-15\s*$", block, re.MULTILINE):
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must run directly on macos-15")
            expected_needs = r"^    needs: \[detect-changes\]$"
            if not re.search(expected_needs, block, re.MULTILINE):
                issues.append(f".github/workflows/kagistore-ci.yml: {name} has incorrect job dependencies")
            if "uses: ./.github/actions/prepare-macos-build" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must use the shared macOS prepare action")
            if "save-cache: 'false'" not in block:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must save its job-scoped cache after building")
        cache_prefixes = {"core-test": "kagistore-core-", "simulator-test": "kagistore-sim-", "build-ipa": "kagistore-ipa-"}
        for name, prefix in cache_prefixes.items():
            if f"cache-key: {prefix}" not in mac_jobs[name] or f"key: {prefix}" not in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must use its isolated {prefix} cache key")

        required_fragments = {
            "core-test": ["swift test --package-path KagiStoreCore --parallel", "scripts/ci-preflight.py"],
            "simulator-test": ["scripts/ci-simulator-test.sh", "scripts/generate-icons.sh"],
            "build-ipa": [
                "make lint", "scripts/ci-preflight.py", "xcodebuild archive", "-parallelizeTargets",
                "COMPILER_INDEX_STORE_ENABLE=NO", "CODE_SIGNING_ALLOWED=NO", "ARCHS=arm64",
                "scripts/ci-preipa-launch-smoke.sh", "scripts/package-ipa.sh", "actions/upload-artifact@",
            ],
        }
        for name, fragments in required_fragments.items():
            missing = [fragment for fragment in fragments if fragment not in mac_jobs[name]]
            if missing:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} is missing required steps/flags: {missing}")
        for name in ("core-test", "simulator-test"):
            if "inputs.action_mode" not in mac_jobs[name] or "inputs.skip_tests" not in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must honor dispatch mode and test-skip inputs")
        build_gate = mac_jobs["build-ipa"]
        if "inputs.action_mode" not in build_gate or "needs.core-test" in build_gate or "needs.simulator-test" in build_gate:
            issues.append(".github/workflows/kagistore-ci.yml: build-ipa must stay independent of both full test jobs")
        smoke_step = "scripts/ci-preipa-launch-smoke.sh"
        package_step = "scripts/package-ipa.sh"
        if smoke_step not in build_gate or package_step not in build_gate or build_gate.index(smoke_step) > build_gate.index(package_step):
            issues.append(".github/workflows/kagistore-ci.yml: pre-IPA live launch verification must run before IPA packaging")
        if "mkdir -p KagiStoreCore/.build" not in mac_jobs["core-test"] or "Ensure Core cache paths exist" not in mac_jobs["core-test"]:
            issues.append(".github/workflows/kagistore-ci.yml: Core cache paths must exist before cache/save")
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
            if "scripts/ci-preboot-simulator.sh" not in mac_jobs[name]:
                issues.append(f".github/workflows/kagistore-ci.yml: {name} must pre-boot an iPhone simulator before compilation")
        sim_gate = mac_jobs["simulator-test"]
        if "outputs.ui_changed" not in sim_gate or "action_mode == 'test-only'" not in sim_gate:
            issues.append(".github/workflows/kagistore-ci.yml: simulator-test must be gated by ui_changed or explicit test-only mode")
        if "needs.detect-changes.outputs.build_number" not in mac_jobs["build-ipa"]:
            issues.append(".github/workflows/kagistore-ci.yml: build-ipa must reuse the detected build number")
        if "outputs.ui_changed != 'true'" not in mac_jobs["build-ipa"] or "inputs.skip_tests == true" not in mac_jobs["build-ipa"]:
            issues.append(".github/workflows/kagistore-ci.yml: inline smoke must be skipped when the parallel UI suite already runs")
        if "api.qrserver.com" not in mac_jobs["build-ipa"] or "artifact-url" not in mac_jobs["build-ipa"] or "120 * 1024 * 1024" not in mac_jobs["build-ipa"]:
            issues.append(".github/workflows/kagistore-ci.yml: IPA summary must include QR download, artifact URL, and 120 MiB warning")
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
    if nightly.is_file() and not re.search(r"^    tags: \[.*(?:nightly|beta|rc).*$", event_block(nightly.read_text(encoding="utf-8"), "push"), re.MULTILINE):
        issues.append(".github/workflows/nightly-beta.yml: prerelease tag filters are missing")
    if stable.is_file() and not re.search(r"^    tags: \['v\*\.\*\.\*'\]$", event_block(stable.read_text(encoding="utf-8"), "push"), re.MULTILINE):
        issues.append(".github/workflows/stable-release.yml: stable v* tag filter is missing")

    qa = WORKFLOW_DIR / "qa-and-monitors.yml"
    if qa.is_file() and not re.search(r"paths-ignore:\s*\[(['\"]?)\*\*\.md\1,\s*(['\"]?)docs/\*\*\2\]", event_block(qa.read_text(encoding="utf-8"), "push")):
        issues.append(".github/workflows/qa-and-monitors.yml: expected docs-aware E2E paths-ignore")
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
    for name in ("nightly-beta.yml", "stable-release.yml"):
        release_text = (WORKFLOW_DIR / name).read_text(encoding="utf-8")
        canary = job_block(release_text, "release")
        for fragment in ("curl -fsSLI", "app-repo.json", "checksums.json", "releases/download/$TAG/$ARTIFACT"):
            if fragment not in canary:
                issues.append(f".github/workflows/{name}: post-release canary is missing {fragment!r}")

    simulator_script = ROOT / "scripts/ci-simulator-test.sh"
    if not simulator_script.is_file() or not re.search(r"\"xcrun\",\s*\"simctl\",\s*\"list\",\s*\"devices\",\s*\"available\"", simulator_script.read_text(encoding="utf-8")):
        issues.append("scripts/ci-simulator-test.sh: dynamic simctl available-device discovery is missing")
    preipa_script = ROOT / "scripts/ci-preipa-launch-smoke.sh"
    preipa_text = preipa_script.read_text(encoding="utf-8") if preipa_script.is_file() else ""
    for fragment in (
        "xcodebuild build", "-derivedDataPath \"$derived_data\"", "-parallelizeTargets",
        "COMPILER_INDEX_STORE_ENABLE=NO", "ONLY_ACTIVE_ARCH=YES", "ARCHS=arm64",
        "ci-preboot-simulator-id", "simctl install", "simctl launch --console-pty booted",
        "simctl terminate booted", "process_is_alive", "process_check_log", "seq 1 5",
        "preipa-launch-crash-reports",
    ):
        if fragment not in preipa_text:
            issues.append(f"scripts/ci-preipa-launch-smoke.sh: inline launch verification is missing {fragment!r}")
    return issues


def main() -> int:
    issues = audit_workflows()
    if issues:
        for issue in issues:
            print(f"ERROR: {issue}")
        return 1
    print("Workflow audit passed: seven workflows retain safe dispatch paths, shallow parallel CI, stable build caches, release canaries, and the inline launch gate.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
