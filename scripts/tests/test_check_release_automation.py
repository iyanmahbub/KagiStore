"""Tests for scripts/check_release_automation.py.

The preflight is only worth having if it fails when the wiring breaks, so each test
breaks one thing in a copy of the workflows and asserts the exact complaint.
"""

from __future__ import annotations

import importlib.util
import json
import plistlib
import shutil
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
BUNDLE = "app.kagistore.ios"
ASSET_URL = "https://github.com/iyanmahbub/KagiStore/releases/download/v1.0.0/KagiStore.ipa"


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


automation = _load("check_release_automation", "scripts/check_release_automation.py")


def make_ipa(directory: Path, *, signed: bool = True, version: str = "1.0.0", build: str = "1") -> Path:
    info = {
        "CFBundleIdentifier": BUNDLE,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "MinimumOSVersion": "17.0",
    }
    path = directory / "KagiStore.ipa"
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/KagiStore.app/Info.plist", plistlib.dumps(info))
        if signed:
            archive.writestr("Payload/KagiStore.app/_CodeSignature/CodeResources", b"<plist/>")
            archive.writestr("Payload/KagiStore.app/embedded.mobileprovision", b"\x30signed")
    return path


class WorkflowPreflightTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.workflows = Path(self._temp.name)
        for name in automation.REQUIRED_WORKFLOWS:
            shutil.copy(REPO_ROOT / ".github" / "workflows" / name, self.workflows / name)
        self._original = automation.WORKFLOWS
        automation.WORKFLOWS = self.workflows
        self.addCleanup(self._restore)

    def _restore(self) -> None:
        automation.WORKFLOWS = self._original

    def problems(self) -> list[str]:
        found: list[str] = []
        automation.check_files(found)
        automation.check_triggers(found)
        automation.check_permissions(found)
        automation.check_asset_discovery(found)
        automation.check_package_verification(found)
        automation.check_publisher_arguments(found)
        automation.check_site_integration(found)
        automation.check_metadata(found)
        automation.check_deployment(found)
        automation.check_rollback(found)
        return found

    def edit(self, name: str, old: str, new: str) -> None:
        path = self.workflows / name
        text = path.read_text()
        self.assertIn(old, text, f"fixture no longer contains {old!r}")
        path.write_text(text.replace(old, new))


    def test_the_apple_signature_gate_is_required_in_both_publish_workflows(self) -> None:
        self.assertIn("scripts/verify_adhoc_ipa.sh", (self.workflows / "release.yml").read_text())
        self.assertTrue((REPO_ROOT / "scripts" / "verify_adhoc_ipa.sh").is_file())

    def test_publisher_must_not_claim_verification_without_macOS(self) -> None:
        self.edit("publish-release.yml", "runs-on: macos-26", "runs-on: ubuntu-latest")
        self.assertIn(
            "publish-release.yml must use macOS to verify Apple code signatures",
            self.problems())

    def testTheCommittedWiringPasses(self) -> None:
        self.assertEqual(self.problems(), [])

    def testAMissingWorkflowIsNamed(self) -> None:
        (self.workflows / "publish-release.yml").unlink()
        self.assertIn(
            "missing workflow: .github/workflows/publish-release.yml", self.problems())

    def testAWorkflowWithoutTheReleaseTriggerIsRefused(self) -> None:
        self.edit("publish-release.yml", "types: [published]", "types: [edited]")
        self.assertIn(
            "publish-release.yml does not run on a published release", self.problems())

    def testAWorkflowWithoutTheDispatchIsRefused(self) -> None:
        self.edit("publish-release.yml", "release-published", "something-else")
        joined = " ".join(self.problems())
        self.assertIn("repository_dispatch", joined)

    def testAMissingPermissionIsNamed(self) -> None:
        self.edit("publish-release.yml", "id-token: write", "id-token: read")
        self.assertIn("publish-release.yml lacks `id-token: write`", self.problems())

    def testAPublisherCallWithoutItsArgumentsIsRefused(self) -> None:
        self.edit("publish-release.yml", "--from-archive", "--without-identity")
        self.assertIn(
            "publish-release.yml calls the publisher without --from-archive", self.problems())

    def testASiteThatIsNeverRebuiltIsRefused(self) -> None:
        self.edit("publish-release.yml", "python3 docs/website/build.py", "true")
        self.assertIn(
            "publish-release.yml does not run docs/website/build.py after publishing",
            self.problems())

    def testDeployingBeforeCommittingIsRefused(self) -> None:
        # Move the deploy step above the commit step in the copied workflow.
        path = self.workflows / "publish-release.yml"
        text = path.read_text()
        deploy_block = text[text.index("      - uses: actions/configure-pages@"):]
        body = text[: text.index("      - uses: actions/configure-pages@")]
        path.write_text(deploy_block + body)
        self.assertIn(
            "publish-release.yml deploys before committing, so it ships stale pages",
            self.problems())

    def testAReleaseWithoutDeploymentIsRefused(self) -> None:
        self.edit("publish-release.yml", "deploy-pages", "nothing-deploys")
        joined = " ".join(self.problems())
        self.assertIn("does not deploy Pages itself", joined)

    def testTheDeployJobMustDependOnThePublishJob(self) -> None:
        self.edit("publish-release.yml", "    needs: publish\n", "")
        self.assertIn(
            "the deploy job does not depend on the publish job, so it can deploy nothing",
            self.problems())

    def testTheDeployJobMustNotRunDuringARehearsal(self) -> None:
        self.edit("publish-release.yml", "    if: ${{ !inputs.dry_run }}\n", "")
        self.assertIn("the deploy job would run during a rehearsal", self.problems())

    def testTheEnvironmentMustNotGateMeasurement(self) -> None:
        self.edit(
            "publish-release.yml",
            "    name: Measure and record\n",
            "    name: Measure and record\n    environment:\n      name: github-pages\n")
        self.assertIn(
            "the publish job carries an environment, so a rehearsal would wait for its "
            "protection rules instead of measuring",
            self.problems())

    def testARollbackPathMustExist(self) -> None:
        self.edit("publish-release.yml", "workflow_dispatch:", "no_manual_entry:")
        joined = " ".join(self.problems())
        self.assertIn("no way to republish or withdraw a release", joined)

    def testAManualEntryPointIsRequired(self) -> None:
        self.edit("publish-release.yml", "workflow_dispatch:", "manual_entry_removed:")
        self.assertIn(
            "publish-release.yml has no workflow_dispatch, so nothing can be rehearsed",
            self.problems())

    def testARehearsalInputIsRequired(self) -> None:
        self.edit("publish-release.yml", "dry_run:", "pretend:")
        self.assertIn(
            "publish-release.yml has no dry_run input, so a release cannot be rehearsed without "
            "publishing it",
            self.problems())

    def testAControlledTestAssetInputIsRequired(self) -> None:
        self.edit("publish-release.yml", "asset_path:", "some_path:")
        self.assertIn(
            "publish-release.yml has no asset_path input, so a controlled test package cannot be "
            "supplied",
            self.problems())

    def testAnUnreadableMetadataFileIsReported(self) -> None:
        found: list[str] = []
        original = automation.RELEASES_PATH
        broken = self.workflows / "releases.json"
        broken.write_text("{ not json")
        automation.RELEASES_PATH = broken
        try:
            automation.check_metadata(found)
        finally:
            automation.RELEASES_PATH = original
        self.assertTrue(any("cannot be read" in problem for problem in found))


class DryRunTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.directory = Path(self._temp.name)
        self.before = automation.RELEASES_PATH.read_bytes()

    def tearDown(self) -> None:
        # A rehearsal must leave production release data exactly as it was.
        self.assertEqual(automation.RELEASES_PATH.read_bytes(), self.before)

    def testAValidPackageIsRehearsedWithoutChangingAnything(self) -> None:
        ipa = make_ipa(self.directory)
        self.assertEqual(automation.main(["--dry-run", "--ipa", str(ipa), "--tag", "v1.0.0"]), 0)

    def testAnUnsignedPackageIsRefused(self) -> None:
        ipa = make_ipa(self.directory, signed=False)
        self.assertEqual(automation.main(["--dry-run", "--ipa", str(ipa)]), 1)

    def testATagThatNamesAnotherVersionIsRefused(self) -> None:
        ipa = make_ipa(self.directory, version="1.0.0")
        self.assertEqual(automation.main(["--dry-run", "--ipa", str(ipa), "--tag", "v2.0.0"]), 1)

    def testAForeignUrlIsRefused(self) -> None:
        ipa = make_ipa(self.directory)
        self.assertEqual(
            automation.main(
                ["--dry-run", "--ipa", str(ipa), "--url", "https://example.com/x.ipa"]),
            1)

    def testARehearsalWithoutAPackageSaysSo(self) -> None:
        self.assertEqual(automation.main(["--dry-run"]), 1)

    def testTheRehearsalProposesTheEntryItWouldWrite(self) -> None:
        import contextlib
        import io

        ipa = make_ipa(self.directory)
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            self.assertEqual(
                automation.main(["--dry-run", "--ipa", str(ipa), "--tag", "v1.0.0"]), 0)
        printed = output.getvalue()
        self.assertIn("sha256:", printed)
        self.assertIn(ASSET_URL, printed.replace("\n", ""))
        self.assertIn("site copy: rebuilt, validated", printed)
        self.assertIn("nothing was committed", printed)


class WorkflowDryRunWiringTests(unittest.TestCase):
    def testTheWorkflowOffersARehearsalInput(self) -> None:
        text = (REPO_ROOT / ".github" / "workflows" / "publish-release.yml").read_text()
        self.assertIn("dry_run:", text)
        self.assertIn("asset_path:", text)

    def testTheRehearsalSkipsEveryWriteAndTheDeployment(self) -> None:
        text = (REPO_ROOT / ".github" / "workflows" / "publish-release.yml").read_text()
        for guarded in ("Commit the refreshed release data", "Rebuild the site"):
            index = text.index(guarded)
            block = text[index : index + 400]
            self.assertIn("if: ${{ !inputs.dry_run }}", block)
        self.assertIn("check_release_automation.py --dry-run", text)


if __name__ == "__main__":
    unittest.main()
