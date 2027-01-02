"""Structural tests for .github/workflows/release.yml.

The workflow cannot run here — it needs a macOS runner, secrets and a tag. What can
be checked without any of that is the order and the guards a defect would break,
which is exactly what went wrong before: the upload ran before the checksum file
existed, a branch dispatch could publish an asset path no release serves, and the
signing keychain would have been deleted before the build used it.

These are text and ordering assertions over the committed YAML, not a run.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
WORKFLOW = REPO_ROOT / ".github" / "workflows" / "release.yml"


def step_names(text: str) -> list[str]:
    return re.findall(r"^      - name: (.+)$", text, flags=re.MULTILINE)


class ReleaseWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.text = WORKFLOW.read_text(encoding="utf-8")

    def test_signing_is_prepared_before_the_build(self):
        names = step_names(self.text)
        self.assertIn("Prepare the signing identity", names)
        self.assertLess(
            names.index("Prepare the signing identity"), names.index("Build IPA"))

    def test_full_release_preflight_runs_before_signing(self):
        names = step_names(self.text)
        self.assertIn("Run full release readiness gate", names)
        self.assertLess(
            names.index("Run full release readiness gate"),
            names.index("Prepare the signing identity"))

    def test_the_keychain_survives_setup_and_is_removed_at_the_end(self):
        self.assertIn("--keep-keychain", self.text)
        names = step_names(self.text)
        self.assertIn("Remove the signing identity", names)
        self.assertEqual(names[-1], "Remove the signing identity")
        self.assertIn("always()", self.text)

    def test_the_profile_is_not_deleted_before_the_export(self):
        self.assertNotIn("--remove-profile-on-exit", self.text)

    def test_every_secret_the_setup_needs_is_injected(self):
        for name in (
            "APPLE_TEAM_ID", "APPLE_CERT_P12_BASE64", "APPLE_CERT_PASSWORD",
            "APPLE_PROFILE_BASE64", "APPLE_KEYCHAIN_PASSWORD",
        ):
            self.assertIn(f"{name}: ${{{{ secrets.{name} }}}}", self.text, name)

    def test_the_build_receives_the_values_the_setup_exported(self):
        for variable in (
            "DEVELOPMENT_TEAM", "PROVISIONING_PROFILE_SPECIFIER", "SIGNING_KEYCHAIN",
        ):
            self.assertRegex(
                self.text,
                rf"\$\{{{variable}:\?",
                f"{variable} must be required, not defaulted")

    def test_publishing_steps_are_tag_gated(self):
        names = step_names(self.text)
        gate = "if: steps.version.outputs.publish == 'true'"
        blocks = re.split(r"^      - name: ", self.text, flags=re.MULTILINE)
        for step in (
            "Create release",
            "Write checksum statement and release metadata",
            "Commit refreshed feed",
        ):
            block = next(b for b in blocks if b.startswith(step))
            self.assertIn(gate, block, f"{step} is not tag-gated")

    def test_the_checksum_file_exists_before_it_is_uploaded(self):
        names = step_names(self.text)
        self.assertLess(
            names.index("Write checksum statement and release metadata"),
            names.index("Create release"))
        upload = self.text[self.text.index("gh release upload"):]
        self.assertIn("build/checksums.txt", upload)

    def test_polished_notes_are_generated_from_the_changelog_before_publication(self):
        names = step_names(self.text)
        self.assertIn("Generate polished release notes", names)
        self.assertLess(
            names.index("Generate polished release notes"),
            names.index("Write checksum statement and release metadata"))
        self.assertIn("scripts/render_release_notes.py", self.text)
        self.assertIn("--notes-file build/release-notes.md", self.text)
        self.assertIn('gh release edit "$TAG" --notes-file build/release-notes.md', self.text)
        self.assertIn('build/release-notes.md \\', self.text)

    def test_release_publication_is_serialized_across_tags(self):
        self.assertIn("group: kagistore-release-publication", self.text)
        self.assertIn("cancel-in-progress: false", self.text)

    def test_tagged_release_uses_a_protected_environment(self):
        self.assertIn("github.ref_type == 'tag' && 'release' || 'validation'", self.text)

    def test_the_manifest_asset_is_uploaded_with_the_package(self):
        upload = self.text[self.text.index("gh release upload"):]
        self.assertIn("build/manifest.plist", upload)

    def test_the_package_url_is_the_tagged_asset_not_latest(self):
        self.assertIn("releases/download/${GITHUB_REF_NAME}/${IPA_FILENAME}", self.text)
        self.assertNotIn(
            "releases/latest/download/${IPA_FILENAME}", self.text)


    def test_the_manifest_url_is_pinned_to_the_same_tag_as_the_ipa(self):
        self.assertIn("releases/download/${GITHUB_REF_NAME}/manifest.plist", self.text)
        self.assertNotIn("releases/latest/download/manifest.plist", self.text)

    def test_the_ipa_is_verified_before_checksum_and_upload(self):
        self.assertIn('scripts/verify_adhoc_ipa.sh "build/$IPA_FILENAME"', self.text)
        names = step_names(self.text)
        self.assertLess(
            names.index("Verify Apple code signature and Ad Hoc profile"),
            names.index("Compute checksum and size"))

    def test_the_release_never_bypasses_the_build_script(self):
        # A direct xcodebuild call here would skip signature verification.
        self.assertNotIn("xcodebuild archive", self.text)

    def test_metadata_is_validated_before_it_is_committed(self):
        block = self.text[self.text.index(
            "Write checksum statement and release metadata"):]
        block = block[:block.index("Create release")]
        self.assertIn("scripts/check_release_metadata.py", block)

    def test_nothing_writes_apple_credentials_into_the_repository(self):
        for pattern in ("echo ${{ secrets.", "printenv", "set -x"):
            self.assertNotIn(pattern, self.text, pattern)


class BuildScriptContractTests(unittest.TestCase):
    """The workflow's flags must be flags the build script actually has."""

    def test_every_flag_used_by_the_workflow_exists_in_the_script(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        script = (REPO_ROOT / "scripts" / "build_ipa.sh").read_text(encoding="utf-8")
        # Only the arguments handed to build_ipa.sh count: the step also carries
        # flags for gh and generate_feed, which the script never sees.
        start = workflow.index("./scripts/build_ipa.sh")
        invocation = workflow[start:]
        invocation = invocation[:invocation.index("\n\n")]
        used = set(re.findall(r"(--[a-z-]+)", invocation))
        declared = set(re.findall(r"^\s+(--[a-z-]+)\)", script, flags=re.MULTILINE))
        missing = {flag for flag in used if flag not in declared}
        self.assertEqual(missing, set(), f"build_ipa.sh has no {sorted(missing)}")

    def test_the_signing_setup_flags_exist_in_its_script(self):
        workflow = WORKFLOW.read_text(encoding="utf-8")
        script = (REPO_ROOT / "scripts" / "ci_signing_setup.sh").read_text(encoding="utf-8")
        start = workflow.index("./scripts/ci_signing_setup.sh")
        invocation = workflow[start:]
        invocation = invocation[:invocation.index("\n\n")]
        used = set(re.findall(r"(--[a-z-]+)", invocation))
        declared = set(re.findall(r"^\s+(--[a-z-]+)\)", script, flags=re.MULTILINE))
        self.assertEqual(
            {flag for flag in used if flag not in declared}, set())


if __name__ == "__main__":
    unittest.main()
