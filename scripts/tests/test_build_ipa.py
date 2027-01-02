"""Executable tests for scripts/build_ipa.sh.

Every xcodebuild invocation here is a stub on PATH. The tests do not claim that a
real archive, export or signature was produced; they prove the *control flow* of
the script around a build: that a failing archive or export stops it with the real
status, that a pretty-printer cannot mask a failure, that an empty or unsigned or
wrong-team package is never published, and that the OTA manifest points at the
package.

These run on Linux because the script only requires `xcodebuild`, `xcodegen` and
`codesign` to exist, and those are stubs.
"""

from __future__ import annotations

import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT = REPO_ROOT / "scripts" / "build_ipa.sh"
BRANDING = REPO_ROOT / "config" / "branding.json"

XCODEGEN_STUB = """#!/usr/bin/env bash
exit 0
"""


def write_executable(path: Path, body: str) -> None:
    path.write_text(body, encoding="utf-8")
    path.chmod(0o755)


class BuildFixture:
    """A throwaway copy of the parts of the repo the script reads and writes."""

    def __init__(self, root: Path):
        self.root = root
        self.bin = root / "bin"
        self.bin.mkdir()
        write_executable(self.bin / "xcodegen", XCODEGEN_STUB)
        (root / "config").mkdir()
        shutil.copy(BRANDING, root / "config" / "branding.json")
        (root / "scripts").mkdir()
        for name in ("build_ipa.sh", "ota_manifest.py"):
            shutil.copy(REPO_ROOT / "scripts" / name, root / "scripts" / name)
        self.ipa_name = json.loads(BRANDING.read_text())["ipa_filename"]

    def xcodebuild(self, body: str) -> None:
        write_executable(self.bin / "xcodebuild", body)

    def codesign(self, body: str) -> None:
        write_executable(self.bin / "codesign", body)

    def run(self, *arguments: str, extra_env: dict | None = None):
        environment = {
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "HOME": str(self.root),
        }
        environment.update(extra_env or {})
        return subprocess.run(
            ["bash", str(self.root / "scripts" / "build_ipa.sh"), *arguments],
            capture_output=True,
            text=True,
            cwd=self.root,
            env=environment,
            timeout=180,
        )

    def published(self, name: str) -> Path:
        return self.root / "build" / name


# A stub that creates the archive and export the way xcodebuild does.
ARCHIVE_OK = """#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == "archive" ]]; then
  archive=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -archivePath) archive="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  mkdir -p "$archive"
  echo "** ARCHIVE SUCCEEDED **"
  exit 0
fi
if [[ "$1" == "-exportArchive" ]]; then
  export_path=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -exportPath) export_path="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  mkdir -p "$export_path"
  head -c 4096 /dev/urandom > "$export_path/KagiStore.ipa"
  echo "** EXPORT SUCCEEDED **"
  exit 0
fi
exit 0
"""

ARCHIVE_FAIL = """#!/usr/bin/env bash
set -euo pipefail
echo "CompileSwift normal arm64"
echo "/Users/runner/KagiStore/Foo.swift:12:5: error: cannot find 'Widget' in scope"
exit 65
"""

EXPORT_FAIL = """#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == "archive" ]]; then
  archive=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -archivePath) archive="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  mkdir -p "$archive"
  exit 0
fi
echo "error: No signing certificate \\"iOS Distribution\\" found"
exit 70
"""

EXPORT_EMPTY = """#!/usr/bin/env bash
set -euo pipefail
if [[ "$1" == "archive" ]]; then
  archive=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -archivePath) archive="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  mkdir -p "$archive"
  exit 0
fi
export_path=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    -exportPath) export_path="$2"; shift 2 ;;
    *) shift ;;
  esac
done
mkdir -p "$export_path"
: > "$export_path/KagiStore.ipa"
exit 0
"""


class BuildFailureTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.fixture = BuildFixture(Path(self.directory.name))

    def test_a_failing_archive_stops_the_build_with_the_real_status(self):
        self.fixture.xcodebuild(ARCHIVE_FAIL)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertIn("archive failed with status 65", result.stderr)
        self.assertIn("Nothing was published", result.stderr)

    def test_a_failing_archive_prints_the_compiler_error(self):
        self.fixture.xcodebuild(ARCHIVE_FAIL)
        result = self.fixture.run()
        self.assertIn("cannot find 'Widget' in scope", result.stderr)

    def test_a_failing_archive_leaves_no_package_behind(self):
        self.fixture.xcodebuild(ARCHIVE_FAIL)
        self.fixture.run()
        self.assertFalse(self.fixture.published(self.fixture.ipa_name).exists())

    def test_a_failing_export_stops_with_its_own_status(self):
        self.fixture.xcodebuild(EXPORT_FAIL)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1)
        self.assertIn("export failed with status 70", result.stderr)
        self.assertIn("signing certificate", result.stderr)

    def test_an_empty_exported_package_is_refused(self):
        self.fixture.xcodebuild(EXPORT_EMPTY)
        self.fixture.codesign('#!/usr/bin/env bash\nexit 0\n')
        result = self.fixture.run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("empty", result.stderr)
        self.assertFalse(self.fixture.published(self.fixture.ipa_name).exists())

    def test_an_unsigned_package_is_refused(self):
        self.fixture.xcodebuild(ARCHIVE_OK)
        self.fixture.codesign(
            '#!/usr/bin/env bash\necho "code object is not signed at all" >&2\nexit 1\n')
        result = self.fixture.run()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not signed", result.stderr)
        self.assertFalse(self.fixture.published(self.fixture.ipa_name).exists())

    def test_a_package_signed_by_another_team_is_refused(self):
        self.fixture.xcodebuild(ARCHIVE_OK)
        self.fixture.codesign(
            '#!/usr/bin/env bash\n'
            'echo "Authority=Apple Distribution: Other"\n'
            'echo "TeamIdentifier=ZZZZZ99999"\n')
        result = self.fixture.run("--team-id", "ABCDE12345")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("ABCDE12345", result.stderr)
        self.assertFalse(self.fixture.published(self.fixture.ipa_name).exists())

    def test_an_unknown_export_method_is_refused_before_building(self):
        marker = self.fixture.root / "xcodebuild-was-called"
        self.fixture.xcodebuild(f'#!/usr/bin/env bash\ntouch "{marker}"\nexit 0\n')
        result = self.fixture.run("--export-method", "teleport")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsupported --export-method", result.stderr)
        self.assertFalse(marker.exists())

    def test_unknown_argument_is_rejected(self):
        result = self.fixture.run("--nonsense")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unknown argument", result.stderr)

    def test_a_manifest_without_a_package_url_is_refused(self):
        result = self.fixture.run("--manifest-url", "https://example.com/manifest.plist")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--package-url", result.stderr)


class BuildSuccessTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.fixture = BuildFixture(Path(self.directory.name))
        self.fixture.xcodebuild(ARCHIVE_OK)
        self.fixture.codesign(
            '#!/usr/bin/env bash\n'
            'echo "Authority=Apple Distribution: KagiStore"\n'
            'echo "Authority=Apple Worldwide Developer Relations Certification Authority"\n'
            'echo "TeamIdentifier=ABCDE12345"\n')

    def test_a_signed_package_is_published(self):
        result = self.fixture.run("--team-id", "ABCDE12345")
        self.assertEqual(result.returncode, 0, result.stderr)
        published = self.fixture.published(self.fixture.ipa_name)
        self.assertTrue(published.is_file())
        self.assertGreater(published.stat().st_size, 0)

    def test_the_archive_log_is_kept_for_diagnosis(self):
        self.fixture.run("--team-id", "ABCDE12345")
        self.assertTrue((self.fixture.root / "build" / "xcodebuild-archive.log").is_file())
        self.assertTrue((self.fixture.root / "build" / "xcodebuild-export.log").is_file())

    def test_the_ota_manifest_points_at_the_package(self):
        result = self.fixture.run(
            "--team-id", "ABCDE12345",
            "--version", "1.2.3", "--build", "7",
            "--package-url", "https://github.com/x/y/releases/download/v1.2.3/KagiStore.ipa")
        self.assertEqual(result.returncode, 0, result.stderr)
        manifest = plistlib.loads(
            (self.fixture.root / "build" / "manifest.plist").read_bytes())
        asset = manifest["items"][0]["assets"][0]
        self.assertEqual(asset["kind"], "software-package")
        self.assertEqual(
            asset["url"],
            "https://github.com/x/y/releases/download/v1.2.3/KagiStore.ipa")
        self.assertEqual(
            manifest["items"][0]["metadata"]["bundle-version"], "1.2.3")

    def test_the_manifest_is_refused_when_it_would_point_at_a_plist(self):
        result = self.fixture.run(
            "--package-url", "https://example.com/manifest.plist",
            "--manifest-url", "https://example.com/manifest.plist")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(".ipa", result.stderr)

    def test_a_missing_codesign_refuses_to_publish(self):
        (self.fixture.bin / "codesign").unlink()
        result = self.fixture.run("--team-id", "ABCDE12345", extra_env={
            "PATH": f"{self.fixture.bin}:/usr/bin:/bin"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("codesign is unavailable", result.stderr)
        self.assertFalse(self.fixture.published(self.fixture.ipa_name).exists())

    def test_a_pretty_printer_cannot_mask_a_failure(self):
        write_executable(
            self.fixture.bin / "xcbeautify",
            "#!/usr/bin/env bash\ncat >/dev/null\nexit 0\n")
        failing = """#!/usr/bin/env bash
set -euo pipefail
echo "error: build input file cannot be found"
exit 65
"""
        self.fixture.xcodebuild(failing)
        result = self.fixture.run()
        self.assertEqual(result.returncode, 1, "xcbeautify masked the failure")
        self.assertIn("archive failed with status 65", result.stderr)

    def test_the_export_options_record_the_requested_method_and_team(self):
        self.fixture.run(
            "--team-id", "ABCDE12345", "--export-method", "ad-hoc")
        options = plistlib.loads(
            (self.fixture.root / "build" / "ExportOptions.plist").read_bytes())
        self.assertEqual(options["method"], "ad-hoc")
        self.assertEqual(options["teamID"], "ABCDE12345")


if __name__ == "__main__":
    unittest.main()
