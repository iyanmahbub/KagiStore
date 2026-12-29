"""Tests for scripts/publish_release.py.

The measurements are the point: a published release is only as good as the archive
it was measured from, so every refusal is tested with a synthetic package that has
exactly one thing wrong with it.
"""

from __future__ import annotations

import hashlib
import importlib.util
import json
import plistlib
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


publish = _load("publish_release", "scripts/publish_release.py")
release_metadata = _load("check_release_metadata", "scripts/check_release_metadata.py")

BUNDLE = "app.kagistore.ios"
GOOD_URL = (
    "https://github.com/iyanmahbub/KagiStore/releases/download/v1.0.0/KagiStore.ipa"
)


def make_ipa(
    directory: Path,
    name: str = "KagiStore.ipa",
    bundle: str = BUNDLE,
    version: str = "1.0.0",
    build: str = "1",
    minimum: str = "17.0",
    signed: bool = True,
    profile: bool = True,
) -> Path:
    info = {
        "CFBundleIdentifier": bundle,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": build,
        "MinimumOSVersion": minimum,
    }
    path = directory / name
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("Payload/KagiStore.app/Info.plist", plistlib.dumps(info))
        archive.writestr("Payload/KagiStore.app/KagiStore", b"\x00binary")
        if signed:
            archive.writestr("Payload/KagiStore.app/_CodeSignature/CodeResources", b"<plist/>")
        if profile:
            archive.writestr("Payload/KagiStore.app/embedded.mobileprovision", b"\x30signed")
    return path


def base_metadata() -> dict:
    return {
        "schema": 1,
        "project": "KagiStore",
        "bundleIdentifier": BUNDLE,
        "repository": "https://github.com/iyanmahbub/KagiStore",
        "notes": "Release metadata for the website and for artifact verification.",
        "releases": [
            {
                "version": "0.9.0",
                "build": "9",
                "date": "2026-11-01",
                "channel": "source",
                "status": "unverified",
                "summary": "Earlier entry that must survive publishing.",
                "notes": ["kept"],
                "requirements": [],
                "artifacts": [],
            }
        ],
    }


class PublishReleaseTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.directory = Path(self._temp.name)

    def measure(self, path: Path, version: str = "1.0.0", build: str = "1"):
        return publish.measure(path, BUNDLE, version, build, "17.0")

    # -- measurement ------------------------------------------------------

    def testMeasuresTheArchiveItWasGiven(self) -> None:
        path = make_ipa(self.directory)
        measurement, problems = self.measure(path)
        self.assertEqual(problems, [])
        assert measurement is not None
        self.assertEqual(
            measurement.sha256, hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertEqual(measurement.size_bytes, path.stat().st_size)
        self.assertEqual(measurement.bundle_identifier, BUNDLE)

    def testRefusesAnotherApplication(self) -> None:
        path = make_ipa(self.directory, bundle="com.example.other")
        measurement, problems = self.measure(path)
        self.assertIsNone(measurement)
        self.assertTrue(any("not 'app.kagistore.ios'" in problem for problem in problems))

    def testRefusesAMismatchedVersion(self) -> None:
        path = make_ipa(self.directory, version="1.1.0", build="2")
        measurement, problems = self.measure(path)
        self.assertIsNone(measurement)
        self.assertTrue(any("version" in problem for problem in problems))
        self.assertTrue(any("build" in problem for problem in problems))

    def testRefusesAnUnsignedBundle(self) -> None:
        path = make_ipa(self.directory, signed=False, profile=False)
        measurement, problems = self.measure(path)
        self.assertIsNone(measurement)
        self.assertTrue(any("_CodeSignature" in problem for problem in problems))
        self.assertTrue(any("embedded.mobileprovision" in problem for problem in problems))

    def testRefusesAPackageBelowTheProjectMinimum(self) -> None:
        path = make_ipa(self.directory, minimum="16.4")
        measurement, problems = self.measure(path)
        self.assertIsNone(measurement)
        self.assertTrue(any("below this project's 17.0" in problem for problem in problems))

    def testRefusesAnArchiveWithoutAnAppBundle(self) -> None:
        path = self.directory / "empty.ipa"
        with zipfile.ZipFile(path, "w") as archive:
            archive.writestr("readme.txt", b"nothing here")
        measurement, problems = self.measure(path)
        self.assertIsNone(measurement)
        self.assertTrue(any("exactly one Payload" in problem for problem in problems))

    def testRefusesSomethingThatIsNotAZip(self) -> None:
        path = self.directory / "bad.ipa"
        path.write_bytes(b"not a zip")
        measurement, problems = self.measure(path)
        self.assertIsNone(measurement)
        self.assertEqual(problems, ["the package is not a zip archive"])

    # -- publication ------------------------------------------------------

    def published(self):
        path = make_ipa(self.directory)
        measurement, problems = self.measure(path)
        self.assertEqual(problems, [])
        assert measurement is not None
        return publish.apply_release(
            base_metadata(), measurement, GOOD_URL, "adhoc", [], "2026-12-26")

    def testPublishingCreatesAVerifiedEntryAndKeepsOtherReleases(self) -> None:
        published = self.published()
        self.assertEqual(len(published["releases"]), 2)
        entry = published["releases"][1]
        self.assertEqual(entry["status"], "verified")
        self.assertEqual(entry["channel"], "adhoc")
        artifact = entry["artifacts"][0]
        self.assertEqual(artifact["url"], GOOD_URL)
        self.assertEqual(artifact["name"], "KagiStore.ipa")
        self.assertEqual(artifact["kind"], "ipa")
        self.assertTrue(artifact["verified"])
        self.assertEqual(len(artifact["sha256"]), 64)
        self.assertEqual(published["releases"][0]["summary"], "Earlier entry that must survive publishing.")
        # The result must satisfy the release validator, not merely this test.
        self.assertEqual(release_metadata.check_metadata(published), [])

    def testPublishingTwiceProducesTheSameDocument(self) -> None:
        once = self.published()
        measurement, problems = self.measure(make_ipa(self.directory))
        self.assertEqual(problems, [])
        assert measurement is not None
        twice = publish.apply_release(
            once, measurement, GOOD_URL, "adhoc", [], "2026-12-26")
        self.assertEqual(json.dumps(once), json.dumps(twice))

    def testPublishingAgainAddsADistinctArtifactRatherThanReplacingTheSameUrl(self) -> None:
        once = self.published()
        measurement, problems = self.measure(make_ipa(self.directory))
        self.assertEqual(problems, [])
        assert measurement is not None
        second_url = GOOD_URL.replace("KagiStore.ipa", "KagiStore-again.ipa")
        again = publish.apply_release(
            once, measurement, second_url, "adhoc", [], "2026-12-26")
        self.assertEqual(len(again["releases"][1]["artifacts"]), 2)
        self.assertEqual(again["releases"][1]["status"], "verified")

    # -- command line -----------------------------------------------------

    def testDryRunWritesNothing(self) -> None:
        path = make_ipa(self.directory)
        metadata_path = self.directory / "releases.json"
        metadata_path.write_text(json.dumps(base_metadata(), indent=2))
        before = metadata_path.read_text()
        exit_code = publish.main(
            [
                "--ipa", str(path), "--version", "1.0.0", "--build", "1",
                "--channel", "adhoc", "--url", GOOD_URL,
                "--metadata", str(metadata_path), "--dry-run",
            ])
        self.assertEqual(exit_code, 0)
        self.assertEqual(metadata_path.read_text(), before)

    def testAForeignUrlIsRefusedAndNothingIsWritten(self) -> None:
        path = make_ipa(self.directory)
        metadata_path = self.directory / "releases.json"
        metadata_path.write_text(json.dumps(base_metadata(), indent=2))
        before = metadata_path.read_text()
        exit_code = publish.main(
            [
                "--ipa", str(path), "--version", "1.0.0", "--build", "1",
                "--channel", "adhoc", "--url", "https://example.com/KagiStore.ipa",
                "--metadata", str(metadata_path),
            ])
        self.assertEqual(exit_code, 1)
        self.assertEqual(metadata_path.read_text(), before)

    def testAnUnsignedPackageIsRefusedThroughTheCommandLine(self) -> None:
        path = make_ipa(self.directory, signed=False, profile=False)
        metadata_path = self.directory / "releases.json"
        metadata_path.write_text(json.dumps(base_metadata(), indent=2))
        exit_code = publish.main(
            [
                "--ipa", str(path), "--version", "1.0.0", "--build", "1",
                "--channel", "adhoc", "--url", GOOD_URL,
                "--metadata", str(metadata_path),
            ])
        self.assertEqual(exit_code, 1)
        self.assertEqual(json.loads(metadata_path.read_text())["releases"][0]["status"], "unverified")

class ArchiveIdentityTests(unittest.TestCase):
    """Publishing takes the version from the package, not from the caller."""

    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.directory = Path(self._temp.name)

    def metadata_file(self) -> Path:
        path = self.directory / "releases.json"
        path.write_text(json.dumps(base_metadata(), indent=2))
        return path

    def run_cli(self, *arguments: str) -> int:
        return publish.main(list(arguments))

    def testTheArchiveSuppliesVersionAndBuild(self) -> None:
        ipa = make_ipa(self.directory, version="2.1.0", build="42")
        metadata = self.metadata_file()
        exit_code = self.run_cli(
            "--ipa", str(ipa), "--from-archive", "--channel", "adhoc",
            "--url", GOOD_URL.replace("v1.0.0", "v2.1.0"),
            "--metadata", str(metadata), "--date", "2026-12-26")
        self.assertEqual(exit_code, 0)
        entry = json.loads(metadata.read_text())["releases"][1]
        self.assertEqual(entry["version"], "2.1.0")
        self.assertEqual(entry["build"], "42")
        self.assertEqual(entry["status"], "verified")

    def testATagThatNamesAnotherVersionIsRefused(self) -> None:
        ipa = make_ipa(self.directory, version="2.1.0", build="42")
        metadata = self.metadata_file()
        before = metadata.read_text()
        exit_code = self.run_cli(
            "--ipa", str(ipa), "--from-archive", "--tag", "v2.0.0",
            "--channel", "adhoc", "--url", GOOD_URL, "--metadata", str(metadata))
        self.assertEqual(exit_code, 1)
        self.assertEqual(metadata.read_text(), before)

    def testATagThatAgreesIsAccepted(self) -> None:
        ipa = make_ipa(self.directory, version="1.0.0", build="1")
        metadata = self.metadata_file()
        self.assertEqual(
            self.run_cli(
                "--ipa", str(ipa), "--from-archive", "--tag", "v1.0.0",
                "--channel", "adhoc", "--url", GOOD_URL,
                "--metadata", str(metadata), "--date", "2026-12-26"),
            0)

    def testAnExplicitVersionThatDisagreesWithThePackageIsRefused(self) -> None:
        ipa = make_ipa(self.directory, version="1.0.0", build="1")
        metadata = self.metadata_file()
        self.assertEqual(
            self.run_cli(
                "--ipa", str(ipa), "--version", "1.2.3", "--build", "1",
                "--channel", "adhoc", "--url", GOOD_URL, "--metadata", str(metadata)),
            1)

    def testPublishingTheSameAssetTwiceChangesNothing(self) -> None:
        ipa = make_ipa(self.directory)
        metadata = self.metadata_file()
        arguments = [
            "--ipa", str(ipa), "--from-archive", "--channel", "adhoc",
            "--url", GOOD_URL, "--metadata", str(metadata), "--date", "2026-12-26",
        ]
        self.assertEqual(self.run_cli(*arguments), 0)
        first = metadata.read_text()
        self.assertEqual(self.run_cli(*arguments), 0)
        self.assertEqual(metadata.read_text(), first)


class RollbackTests(unittest.TestCase):
    """A bad publish can be withdrawn without disturbing anything else."""

    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.directory = Path(self._temp.name)
        ipa = make_ipa(self.directory)
        measurement, problems = publish.measure(ipa, BUNDLE, "1.0.0", "1", "17.0")
        assert measurement is not None and not problems
        self.published = publish.apply_release(
            base_metadata(), measurement, GOOD_URL, "adhoc", [], "2026-12-26")

    def testWithdrawingTheOnlyArtifactStopsTheEntryClaimingToBeVerified(self) -> None:
        withdrawn, changed = publish.remove_artifact(self.published, GOOD_URL)
        self.assertTrue(changed)
        entry = withdrawn["releases"][1]
        self.assertEqual(entry["artifacts"], [])
        self.assertEqual(entry["status"], "unverified")
        self.assertEqual(withdrawn["releases"][0]["summary"], "Earlier entry that must survive publishing.")

    def testWithdrawingOneOfTwoArtifactsKeepsTheReleaseVerified(self) -> None:
        second = GOOD_URL.replace("KagiStore.ipa", "KagiStore-other.ipa")
        both = json.loads(json.dumps(self.published))
        both["releases"][1]["artifacts"].append(
            {"name": "KagiStore-other.ipa", "url": second, "sha256": "a" * 64,
             "sizeBytes": 1, "verified": True})
        withdrawn, changed = publish.remove_artifact(both, GOOD_URL)
        self.assertTrue(changed)
        self.assertEqual(withdrawn["releases"][1]["status"], "verified")
        self.assertEqual(len(withdrawn["releases"][1]["artifacts"]), 1)

    def testWithdrawingAnUnknownUrlChangesNothing(self) -> None:
        withdrawn, changed = publish.remove_artifact(self.published, "https://example.com/x.ipa")
        self.assertFalse(changed)
        self.assertEqual(json.dumps(withdrawn), json.dumps(self.published))

    def testWithdrawalIsReachableFromTheCommandLineAndIdempotent(self) -> None:
        metadata = self.directory / "releases.json"
        metadata.write_text(json.dumps(self.published, indent=2))
        self.assertEqual(
            publish.main(["--remove-url", GOOD_URL, "--metadata", str(metadata)]), 0)
        first = metadata.read_text()
        self.assertEqual(json.loads(first)["releases"][1]["status"], "unverified")
        self.assertEqual(
            publish.main(["--remove-url", GOOD_URL, "--metadata", str(metadata)]), 0)
        self.assertEqual(metadata.read_text(), first)


if __name__ == "__main__":
    unittest.main()
