"""Tests for the Pages workflow and the artifact gate.

The workflow is read as text (PyYAML is not available here), so these assert the
properties that matter: least-privilege permissions, one concurrency group, pinned
actions, an explicit push scope, dispatchable refs, and a validation gate that can
only be skipped with a written reason.

The artifact gate is exercised against temporary site copies so the negative cases
are real rather than assumed.
"""

from __future__ import annotations

import importlib.util
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
PAGES = REPO_ROOT / ".github" / "workflows" / "pages.yml"
WORKFLOWS = sorted((REPO_ROOT / ".github" / "workflows").glob("*.yml"))
SITE = REPO_ROOT / "docs" / "website"

SPEC = importlib.util.spec_from_file_location(
    "check_pages_artifacts", REPO_ROOT / "scripts" / "check_pages_artifacts.py")
artifacts = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(artifacts)


class PagesWorkflowTests(unittest.TestCase):
    def setUp(self) -> None:
        self.text = PAGES.read_text(encoding="utf-8")

    def test_it_can_deploy_any_ref(self) -> None:
        self.assertIn("workflow_dispatch:", self.text)
        for name in ("ref:", "override_validation:", "override_reason:"):
            self.assertIn(name, self.text)
        # validate and deploy both check out the requested ref.
        self.assertEqual(self.text.count("ref: ${{ inputs.ref || github.ref }}"), 2)


    def test_every_explicit_regression_pattern_matches_a_test_file(self) -> None:
        patterns = set(re.findall(r"test_[A-Za-z0-9_*.-]+[.]py", self.text))
        self.assertTrue(patterns, "the Pages workflow has no regression-test patterns")
        for pattern in sorted(patterns):
            with self.subTest(pattern=pattern):
                self.assertTrue(list((REPO_ROOT / "scripts" / "tests").glob(pattern)),
                                f"Pages workflow pattern matches no test: {pattern}")

    def test_route_and_release_regression_changes_trigger_site_validation(self) -> None:
        for path in (
            "scripts/check_installation_routes.py",
            "scripts/check_release_automation.py",
            "scripts/publish_release.py",
            "scripts/verify_adhoc_ipa.sh",
            "scripts/check_repo.py",
            "scripts/check_website.py",
            "scripts/check_release_metadata.py",
            "scripts/check_site_data.py",
            "scripts/sync_website_data.py",
            "scripts/generate_feed.py",
            "scripts/tests/test_release_workflow.py",
            "scripts/tests/test_pages_workflow.py",
        ):
            self.assertIn(path, self.text, path)
        self.assertNotIn("scripts/tests/test_*.py", self.text)

    def test_every_branch_can_deploy(self) -> None:
        # A deployable branch is a property of the environment, not of a list in
        # this file: no branch allowlist, and no preview fallback that would
        # quietly turn a deployment into an artifact.
        self.assertIn('branches: ["**"]', self.text)
        self.assertNotIn("branches: [dev, main, master]", self.text)
        self.assertNotIn("deployable:", self.text)
        self.assertNotIn("\n  preview:", self.text)

    def test_permissions_stay_least_privilege(self) -> None:
        self.assertIn("permissions:\n  contents: read\n  pages: write\n  id-token: write",
                      self.text)
        self.assertNotIn("contents: write", self.text)

    def test_one_deployment_group_is_serialized_without_cancelling_active_deploys(self) -> None:
        self.assertIn("group: pages", self.text)
        self.assertIn("cancel-in-progress: false", self.text)

    def test_deployment_skips_if_the_validated_branch_has_advanced(self) -> None:
        self.assertIn("source_sha: ${{ steps.source.outputs.sha }}", self.text)
        self.assertIn('git ls-remote origin "refs/heads/$SOURCE_BRANCH"', self.text)
        self.assertIn('steps.latest.outputs.stale != \'true\'', self.text)

    def test_the_gate_runs_before_upload(self) -> None:
        for command in ("docs/website/build.py --check", "scripts/check_site_data.py",
                        "scripts/check_website.py", "scripts/check_repo.py",
                        "scripts/check_pages_artifacts.py"):
            self.assertIn(command, self.text, command)
        self.assertLess(self.text.index("scripts/check_pages_artifacts.py"),
                        self.text.index("upload-pages-artifact"))


    def test_stale_generated_pages_are_exported_but_never_pass_the_gate(self) -> None:
        self.assertIn("id: committed_pages", self.text)
        self.assertIn("continue-on-error: true", self.text)
        self.assertIn("actions/upload-artifact@", self.text)
        self.assertIn("generated-website-${{ github.run_id }}", self.text)
        self.assertIn("steps.committed_pages.outcome == 'failure'", self.text)
        self.assertIn("Refuse deployment while committed pages are stale", self.text)
        self.assertIn("exit 1", self.text)


    def test_stale_page_reconciliation_keeps_both_committed_and_generated_snapshots(self) -> None:
        self.assertIn("committed-website-${{ github.run_id }}", self.text)
        self.assertIn("generated-website-${{ github.run_id }}", self.text)
        self.assertIn("Upload the committed website snapshot before regeneration", self.text)
        self.assertIn("Upload the generated website snapshot for reconciliation", self.text)


    def test_installation_and_release_regressions_run_before_site_artifact_validation(self) -> None:
        self.assertIn("Run installation, website and release regression tests", self.text)
        for pattern in ("test_route_plan.py", "test_check_installation_routes.py",
                        "test_website_build.py", "test_check_release_automation.py",
                        "test_publish_release.py", "test_release_workflow.py"):
            self.assertIn(pattern, self.text)
        self.assertLess(self.text.index("test_pages_workflow.py"),
                        self.text.index("- name: Check the built site as an artifact"))

    def test_the_gate_can_only_be_skipped_with_a_reason(self) -> None:
        self.assertIn("inputs.override_validation && inputs.override_reason == ''", self.text)
        self.assertIn("exit 1", self.text)
        self.assertGreaterEqual(self.text.count("if: ${{ !inputs.override_validation }}"), 6)

    def test_the_environment_policy_is_diagnosed_rather_than_suffered(self) -> None:
        # The github-pages environment still evaluates the run's own ref, and this
        # workflow cannot change that setting. So it states which ref is deploying
        # and names the exact setting that decides the rest, on every run.
        self.assertIn("::notice title=Deploying::", self.text)
        self.assertIn("refs/heads/dev|refs/heads/main|refs/heads/master", self.text)
        self.assertIn("Deployment branches", self.text)
        self.assertIn("No restriction", self.text)

    def test_the_deploy_job_follows_validation_without_a_condition(self) -> None:
        self.assertNotIn("  preview:", self.text)
        deploy = self.text[self.text.index("  deploy:"):]
        self.assertIn("needs: validate", deploy)
        self.assertNotIn("if: ${{ needs.validate.outputs", deploy)
        self.assertIn("environment:\n      name: github-pages", deploy)
        self.assertIn("upload-pages-artifact@", deploy)
        self.assertIn("deploy-pages@", deploy)

    def test_an_override_is_recorded(self) -> None:
        self.assertIn("::warning title=Validation skipped::", self.text)

    def test_every_action_is_pinned_to_a_commit(self) -> None:
        for workflow in WORKFLOWS:
            text = workflow.read_text(encoding="utf-8")
            for use in re.findall(r"uses:\s*(\S+)", text):
                if use.startswith("./"):
                    continue
                self.assertRegex(use, r"@[0-9a-f]{40}$",
                                 f"{workflow.name} uses an unpinned action: {use}")


class ArtifactGateTests(unittest.TestCase):
    def test_this_site_passes(self) -> None:
        """The site this commit publishes passes the gate.

        Asserted against the files git tracks rather than the live working tree:
        importing the builder during a test run can leave a `__pycache__` behind,
        and the gate refuses that — correctly, because `upload-pages-artifact`
        uploads the tree, not the commit. That is a property of the test run, not
        of the site, so the gate is exercised on exactly what a checkout deploys.
        """
        tracked = subprocess.run(
            ["git", "-C", str(REPO_ROOT), "ls-files", "docs/website"],
            check=True, capture_output=True, text=True).stdout.splitlines()
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "website"
            for entry in tracked:
                if not entry.startswith("docs/website/"):
                    continue
                relative = Path(entry[len("docs/website/"):])
                destination = target / relative
                destination.parent.mkdir(parents=True, exist_ok=True)
                shutil.copy2(SITE / relative, destination)
            original_root, original_data = artifacts.SITE_ROOT, artifacts.DATA_ROOT
            artifacts.SITE_ROOT = target
            artifacts.DATA_ROOT = target / "data"
            try:
                self.assertEqual(artifacts.main(), 0)
            finally:
                artifacts.SITE_ROOT = original_root
                artifacts.DATA_ROOT = original_data

    def _copy(self) -> Path:
        directory = Path(tempfile.mkdtemp())
        target = directory / "website"
        shutil.copytree(SITE, target)
        return target

    def test_a_broken_link_is_reported(self) -> None:
        target = self._copy()
        page = target / "faq.html"
        page.write_text(page.read_text(encoding="utf-8").replace(
            "</body>", '<a href="missing-page.html">x</a></body>'), encoding="utf-8")
        original = artifacts.SITE_ROOT
        artifacts.SITE_ROOT = target
        try:
            problems = artifacts.check_links()
        finally:
            artifacts.SITE_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(any("missing-page.html" in problem for problem in problems))

    def test_a_loopback_link_is_reported(self) -> None:
        target = self._copy()
        page = target / "faq.html"
        page.write_text(page.read_text(encoding="utf-8").replace(
            "</body>", '<a href="http://localhost:8080/x">x</a></body>'), encoding="utf-8")
        original = artifacts.SITE_ROOT
        artifacts.SITE_ROOT = target
        try:
            problems = artifacts.check_links()
        finally:
            artifacts.SITE_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(any("loopback" in problem for problem in problems))

    def test_a_page_missing_from_the_sitemap_is_reported(self) -> None:
        target = self._copy()
        (target / "sitemap.xml").write_text(
            (target / "sitemap.xml").read_text(encoding="utf-8").replace(
                "<loc>", "<loc>", 1), encoding="utf-8")
        text = (target / "sitemap.xml").read_text(encoding="utf-8")
        text = re.sub(r"<url>\s*<loc>[^<]*faq\.html</loc>[^<]*</url>", "", text)
        (target / "sitemap.xml").write_text(text, encoding="utf-8")
        original = artifacts.SITE_ROOT
        artifacts.SITE_ROOT = target
        try:
            problems = artifacts.check_sitemap()
        finally:
            artifacts.SITE_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(any("faq.html" in problem for problem in problems))


    def test_a_parent_directory_link_cannot_escape_the_published_root(self) -> None:
        target = self._copy()
        page = target / "faq.html"
        page.write_text(page.read_text(encoding="utf-8").replace(
            "</body>", '<a href="../../README.md">x</a></body>'), encoding="utf-8")
        original = artifacts.SITE_ROOT
        artifacts.SITE_ROOT = target
        try:
            problems = artifacts.check_links()
        finally:
            artifacts.SITE_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(any("outside the published website" in problem for problem in problems))

    def test_a_symlink_is_never_publishable(self) -> None:
        target = self._copy()
        outside = target.parent / "outside.txt"
        outside.write_text("not part of the site", encoding="utf-8")
        (target / "leak.txt").symlink_to(outside)
        original = artifacts.SITE_ROOT
        artifacts.SITE_ROOT = target
        try:
            problems = artifacts.check_stray_files()
        finally:
            artifacts.SITE_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(any("symbolic link" in problem for problem in problems))

    def test_a_link_through_an_internal_symlink_is_rejected(self) -> None:
        target = self._copy()
        outside = target.parent / "outside"
        outside.mkdir()
        (outside / "secret.html").write_text("<h1>outside</h1>", encoding="utf-8")
        (target / "alias").symlink_to(outside, target_is_directory=True)
        page = target / "faq.html"
        page.write_text(page.read_text(encoding="utf-8").replace(
            "</body>", '<a href="alias/secret.html">x</a></body>'), encoding="utf-8")
        original = artifacts.SITE_ROOT
        artifacts.SITE_ROOT = target
        try:
            problems = artifacts.check_links()
        finally:
            artifacts.SITE_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(any("outside the published website" in problem for problem in problems))

    def test_a_malformed_digest_is_reported(self) -> None:
        # The site ships no verified digest yet, so the fixture states one.
        target = self._copy()
        data = target / "data" / "releases.json"
        data.write_text(
            '{"version": "1.0.0", "asset": {"name": "KagiStore.ipa", '
            '"sha256": "not-a-digest"}}',
            encoding="utf-8")
        original = artifacts.DATA_ROOT
        artifacts.DATA_ROOT = target / "data"
        try:
            problems = artifacts.check_digests()
        finally:
            artifacts.DATA_ROOT = original
            shutil.rmtree(target.parent)
        self.assertTrue(problems)


if __name__ == "__main__":
    unittest.main()
