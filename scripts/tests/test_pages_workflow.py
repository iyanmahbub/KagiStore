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
        self.assertEqual(self.text.count("ref: ${{ inputs.ref || github.ref }}"), 3)

    def test_pushes_are_scoped_to_the_release_branches(self) -> None:
        self.assertIn("branches: [dev, main, master]", self.text)
        self.assertNotIn('branches: ["**"]', self.text)

    def test_permissions_stay_least_privilege(self) -> None:
        self.assertIn("permissions:\n  contents: read\n  pages: write\n  id-token: write",
                      self.text)
        self.assertNotIn("contents: write", self.text)

    def test_one_deployment_group_is_kept(self) -> None:
        self.assertIn("group: pages", self.text)
        self.assertIn("cancel-in-progress: true", self.text)

    def test_the_gate_runs_before_upload(self) -> None:
        for command in ("docs/website/build.py --check", "scripts/check_site_data.py",
                        "scripts/check_website.py", "scripts/check_repo.py",
                        "scripts/check_pages_artifacts.py"):
            self.assertIn(command, self.text, command)
        self.assertLess(self.text.index("scripts/check_pages_artifacts.py"),
                        self.text.index("upload-pages-artifact"))

    def test_the_gate_can_only_be_skipped_with_a_reason(self) -> None:
        self.assertIn("inputs.override_validation && inputs.override_reason == ''", self.text)
        self.assertIn("exit 1", self.text)
        self.assertGreaterEqual(self.text.count("if: ${{ !inputs.override_validation }}"), 6)

    def test_the_environment_policy_is_diagnosed_rather_than_suffered(self) -> None:
        # The github-pages environment decides on the run's own ref, so the
        # workflow says so before a deployment can be rejected.
        self.assertIn("outputs:\n      deployable: ${{ steps.policy.outputs.deployable }}", self.text)
        self.assertIn("refs/heads/dev|refs/heads/main|refs/heads/master", self.text)
        self.assertIn("Deployment branches", self.text)
        self.assertIn("deployment branch policy", self.text)

    def test_an_unlisted_ref_gets_a_preview_instead_of_a_rejection(self) -> None:
        self.assertIn("  preview:", self.text)
        preview = self.text[self.text.index("  preview:"):self.text.index("  deploy:")]
        self.assertNotIn("environment:", preview)
        self.assertIn("if: ${{ needs.validate.outputs.deployable != 'true' }}", preview)
        self.assertIn("upload-artifact@", preview)
        self.assertIn("if-no-files-found: error", preview)
        deploy = self.text[self.text.index("  deploy:"):]
        self.assertIn("if: ${{ needs.validate.outputs.deployable == 'true' }}", deploy)
        self.assertIn("environment:", deploy)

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
        self.assertEqual(artifacts.main(), 0)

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
