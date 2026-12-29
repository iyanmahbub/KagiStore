"""End-to-end test of the release-to-website pipeline, run locally.

GitHub Actions cannot be executed here, so this test runs the same sequence the
workflow runs — measure the asset, record it, rebuild the site — against a copied
website tree, and asserts the outcome the workflow asserts: a verified release with
a real checksum, pages that render it, an unchanged document when the same asset is
published twice, and an untouched document when the asset is bad.

The asset is a synthetic package built to the archive's shape. It is not a device
capture and does not claim to be one.
"""

from __future__ import annotations

import importlib.util
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
BUNDLE = "app.kagistore.ios"
TAG = "v1.0.0"
ASSET = "KagiStore.ipa"
ASSET_URL = f"https://github.com/iyanmahbub/KagiStore/releases/download/{TAG}/{ASSET}"


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


publish = _load("publish_release_pipeline", "scripts/publish_release.py")
release_metadata = _load("check_release_metadata_pipeline", "scripts/check_release_metadata.py")


def make_ipa(directory: Path, *, signed: bool = True, version: str = "1.0.0", build: str = "1") -> Path:
    info = {
        "CFBundleIdentifier": BUNDLE,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "MinimumOSVersion": "17.0",
    }
    path = directory / ASSET
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/KagiStore.app/Info.plist", plistlib.dumps(info))
        if signed:
            archive.writestr("Payload/KagiStore.app/_CodeSignature/CodeResources", b"<plist/>")
            archive.writestr("Payload/KagiStore.app/embedded.mobileprovision", b"\x30signed")
    return path


class ReleaseToWebsiteTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.root = Path(self._temp.name)
        # A copy of the real website, so the build step exercised is the shipping one.
        shutil.copytree(REPO_ROOT / "docs" / "website", self.root / "website")
        self.site = self.root / "website"
        self.metadata = self.site / "data" / "releases.json"
        self.metadata.write_text(
            json.dumps(
                {
                    "schema": 1,
                    "project": "KagiStore",
                    "bundleIdentifier": BUNDLE,
                    "repository": "https://github.com/iyanmahbub/KagiStore",
                    "notes": "fixture",
                    "releases": [
                        {
                            "version": "0.9.0", "build": "9", "date": "2026-11-01",
                            "channel": "source", "status": "unverified",
                            "summary": "Earlier release that must survive.", "notes": [],
                            "requirements": [], "artifacts": [],
                        }
                    ],
                },
                indent=2,
            )
            + "\n")

    def publish_asset(self, ipa: Path, *, tag: str = TAG) -> int:
        return publish.main(
            [
                "--ipa", str(ipa), "--from-archive", "--tag", tag,
                "--channel", "adhoc", "--url", ASSET_URL,
                "--metadata", str(self.metadata), "--date", "2026-12-26",
            ])

    def build_site(self) -> None:
        result = subprocess.run(
            [sys.executable, str(self.site / "build.py")],
            capture_output=True, text=True)
        self.assertEqual(result.returncode, 0, result.stderr)

    def testAPublishedAssetBecomesAVerifiedReleaseTheSiteRenders(self) -> None:
        ipa = make_ipa(self.root)
        self.assertEqual(self.publish_asset(ipa), 0)

        document = json.loads(self.metadata.read_text())
        self.assertEqual(release_metadata.check_metadata(document), [])
        entry = document["releases"][1]
        self.assertEqual(entry["status"], "verified")
        self.assertEqual(entry["channel"], "adhoc")
        artifact = entry["artifacts"][0]
        self.assertEqual(artifact["url"], ASSET_URL)
        self.assertTrue(artifact["verified"])

        # The release page renders this file in the browser, so the file is the
        # contract: version, changelog summary, download URL and checksum.
        published = (self.site / "data" / "releases.json").read_text()
        self.assertIn("1.0.0", published)
        self.assertIn(artifact["sha256"], published)
        self.assertIn(ASSET_URL, published)
        self.assertIn(entry["summary"], published)
        # The previous release is still described, so a rollback target exists.
        self.assertIn("0.9.0", published)

        self.build_site()
        releases_page = (self.site / "releases.html").read_text()
        self.assertIn("data/releases.json", releases_page)
        # The page is rendered by script; assert the renderer reads the fields the
        # publisher writes, which is what makes the entry visible at all.
        script = (self.site / "assets" / "site.js").read_text()
        for field in ("sha256", "artifacts", "version"):
            self.assertIn(field, script)

    def testPublishingTheSameAssetAgainWritesNoByte(self) -> None:
        ipa = make_ipa(self.root)
        self.assertEqual(self.publish_asset(ipa), 0)
        first = self.metadata.read_bytes()
        self.assertEqual(self.publish_asset(ipa), 0)
        self.assertEqual(self.metadata.read_bytes(), first)

    def testAnUnsignedAssetIsRefusedAndTheLastGoodReleaseStays(self) -> None:
        good = make_ipa(self.root)
        self.assertEqual(self.publish_asset(good), 0)
        after_good = self.metadata.read_bytes()

        unsigned = make_ipa(self.root, signed=False, version="2.0.0", build="2")
        self.assertEqual(self.publish_asset(unsigned), 1)
        self.assertEqual(self.metadata.read_bytes(), after_good)

    def testAForeignTagIsRefusedAndNothingIsRecorded(self) -> None:
        ipa = make_ipa(self.root)
        before = self.metadata.read_bytes()
        self.assertEqual(self.publish_asset(ipa, tag="v9.9.9"), 1)
        self.assertEqual(self.metadata.read_bytes(), before)

    def testAWithdrawnArtifactStopsBeingOffered(self) -> None:
        ipa = make_ipa(self.root)
        self.assertEqual(self.publish_asset(ipa), 0)
        self.assertEqual(
            publish.main(["--remove-url", ASSET_URL, "--metadata", str(self.metadata)]), 0)
        document = json.loads(self.metadata.read_text())
        self.assertEqual(document["releases"][1]["status"], "unverified")
        self.assertEqual(document["releases"][1]["artifacts"], [])
        published = (self.site / "data" / "releases.json").read_text()
        self.assertNotIn(ASSET_URL, published)


class WorkflowWiringTests(unittest.TestCase):
    """The workflow must call one publisher and must deploy what it commits."""

    def workflow(self, name: str) -> str:
        return (REPO_ROOT / ".github" / "workflows" / name).read_text()

    def testThePublishWorkflowReactsToAReleaseAndDispatches(self) -> None:
        text = self.workflow("publish-release.yml")
        self.assertIn("release:", text)
        self.assertIn("types: [published]", text)
        self.assertIn("repository_dispatch:", text)
        self.assertIn("release-published", text)
        self.assertIn("workflow_dispatch:", text)

    def testThePublishWorkflowMeasuresTheAssetItDownloaded(self) -> None:
        text = self.workflow("publish-release.yml")
        self.assertIn("gh release download", text)
        self.assertIn("scripts/publish_release.py", text)
        self.assertIn("--from-archive", text)
        self.assertIn("--tag", text)
        self.assertIn("check_release_metadata.py", text)

    def testThePublishWorkflowDeploysBecauseATokenPushCannotTriggerPages(self) -> None:
        text = self.workflow("publish-release.yml")
        self.assertIn("deploy-pages", text)
        self.assertIn("upload-pages-artifact", text)
        self.assertIn("concurrency:", text)

    def testTheReleaseWorkflowDelegatesInsteadOfWritingMetadataByHand(self) -> None:
        text = self.workflow("release.yml")
        self.assertIn("scripts/publish_release.py", text)
        self.assertIn("--from-archive", text)
        self.assertIn("client_payload[tag]", text)
        self.assertNotIn('"status": "unverified"', text)

    def testNoWorkflowWritesReleaseMetadataOutsideThePublisher(self) -> None:
        for name in ("release.yml", "publish-release.yml", "ci.yml", "unsigned-ipa.yml", "pages.yml"):
            text = self.workflow(name)
            self.assertNotIn('data["releases"].append', text, name)


if __name__ == "__main__":
    unittest.main()
