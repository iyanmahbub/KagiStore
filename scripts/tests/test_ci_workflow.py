"""Structural regression tests for the smart CI and unsigned IPA workflows."""

from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CI = (ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
UNSIGNED = (ROOT / ".github" / "workflows" / "unsigned-ipa.yml").read_text(
    encoding="utf-8")


def job_block(workflow: str, job_name: str) -> str:
    marker = f"  {job_name}:"
    start = workflow.index(marker)
    following = re.search(r"\n  [A-Za-z0-9_-]+:\n", workflow[start + len(marker):])
    end = start + len(marker) + following.start() if following else len(workflow)
    return workflow[start + len(marker):end]


class CIWorkflowTests(unittest.TestCase):
    def test_pull_request_is_the_single_automatic_ci_event(self) -> None:
        triggers = CI.split("permissions:", 1)[0]
        self.assertIn("pull_request:", triggers)
        self.assertNotIn("\n  push:", triggers)

    def test_manual_and_pull_request_runs_share_one_concurrency_group(self) -> None:
        self.assertIn(
            "group: ci-${{ github.event.pull_request.head.ref || github.ref_name }}", CI)

    def test_macos_jobs_run_once_after_fast_checks_and_format_repair(self) -> None:
        for job in ("kit-tests", "app-build"):
            block = job_block(CI, job)
            self.assertIn("needs.swift-format.outputs.formatted != 'true'", block, job)
            self.assertNotIn("github.event_name != 'push'", block, job)

    def test_expensive_macos_jobs_wait_for_all_fast_checks(self) -> None:
        for job in ("kit-tests", "app-build"):
            block = job_block(CI, job)
            self.assertIn("needs: [hygiene, javascript, swift-format]", block, job)

    def test_automatic_ci_always_runs_the_full_preflight(self) -> None:
        block = job_block(CI, "hygiene")
        self.assertIn("run: scripts/preflight.sh", block)
        self.assertNotIn("--fast", block)

    def test_unsigned_build_waits_for_preflight(self) -> None:
        block = job_block(UNSIGNED, "build")
        self.assertIn("needs: preflight", block)
        self.assertIn("needs.preflight.outputs.stale", block)
        self.assertIn("needs.preflight.outputs.refreshed", block)
        self.assertIn("scripts/preflight.sh --fast", UNSIGNED)

    def test_unsigned_preflight_only_rejects_newer_build_relevant_commits(self) -> None:
        self.assertIn("Check whether newer commits affect preflight or IPA inputs", UNSIGNED)
        self.assertIn("scripts/check_latest_build_revision.py", UNSIGNED)
        self.assertIn('git fetch --no-tags origin "refs/heads/$SOURCE_BRANCH"', UNSIGNED)
        self.assertIn("CHECK_STATUS", UNSIGNED)

    def test_generated_branding_is_refreshed_and_committed_before_a_build(self) -> None:
        for command in (
            "scripts/rebrand.sh",
            "docs/website/build.py",
            "scripts/capability_catalogue.py",
            "scripts/generate_feed.py",
            "scripts/preflight.sh",
        ):
            self.assertIn(command, UNSIGNED, command)
        self.assertIn("chore(generated): refresh derived project outputs", UNSIGNED)
        self.assertIn("contents: write", UNSIGNED)

    def test_newest_unsigned_build_request_supersedes_older_runs(self) -> None:
        self.assertIn("cancel-in-progress: true", UNSIGNED)

    def test_compatible_xcode_derived_data_is_cached(self) -> None:
        self.assertIn("actions/cache@0400d5f644dc74513175e3cd8d07132dd4860809", UNSIGNED)
        self.assertIn("path: build/DerivedData", UNSIGNED)
        self.assertNotIn("xcodebuild clean build", UNSIGNED)

    def test_swift_format_repairs_only_deterministic_formatting(self) -> None:
        block = CI.split("  swift-format:", 1)[1].split("\n  kit-tests:", 1)[0]
        self.assertIn("swift-format format --in-place", block)
        self.assertIn("scripts/format-check.sh", block)
        self.assertIn("style(swift): format changed source files", block)
        self.assertIn("gh workflow run ci.yml", block)
        self.assertIn("gh workflow run unsigned-ipa.yml", block)
        self.assertLess(
            block.index("gh workflow run unsigned-ipa.yml"),
            block.index("gh workflow run ci.yml"))
        self.assertIn('git rebase "origin/$SOURCE_BRANCH"', block)
        self.assertIn('git push origin "HEAD:$SOURCE_BRANCH"', block)
        self.assertNotIn("push --force", block)
        self.assertIn("actions/cache@", block)

    def test_macos_jobs_wait_for_formatter_repair_to_finish(self) -> None:
        for job in ("kit-tests", "app-build"):
            block = job_block(CI, job)
            self.assertIn("needs.swift-format.outputs.formatted != 'true'", block)

    def test_test_only_package_changes_do_not_trigger_unsigned_ipa_builds(self) -> None:
        triggers = UNSIGNED.split("permissions:", 1)[0]
        self.assertIn('KagiStoreKit/Sources/**', triggers)
        self.assertNotIn('KagiStoreKit/**', triggers)
        self.assertNotIn('scripts/tests/**', triggers)
        self.assertNotIn('"docs/website/build.py"', triggers)
        self.assertNotIn('.github/workflows/ci.yml', triggers)

    def test_unsigned_ipa_is_uploaded_with_its_uuid_inventory(self) -> None:
        self.assertIn("name: KagiStore-unsigned-ipa", UNSIGNED)
        self.assertIn("build/KagiStore-unsigned.ipa", UNSIGNED)
        self.assertIn("build/KagiStore-unsigned.slice-uuid.txt", UNSIGNED)
        self.assertIn("if-no-files-found: error", UNSIGNED)


if __name__ == "__main__":
    unittest.main()
