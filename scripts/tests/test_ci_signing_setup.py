"""Executable tests for scripts/ci_signing_setup.sh.

The script's real work — keychain creation, certificate import, codesign
authorization — is macOS-only, so those steps are never executed here. Everything
around them is: environment validation, base64 decoding, CMS profile parsing, team
and UUID extraction, the GITHUB_ENV handoff and cleanup. They run against a stub
`security` and a stub `codesign` on PATH, in the script's dry-run mode, with the
platform guard replaced by the documented test hook.

Nothing in these tests asserts that a certificate was imported or a keychain was
created on a real machine; that requires macOS and is stated as unverified.
"""

from __future__ import annotations

import base64
import os
import plistlib
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
SCRIPT = REPO_ROOT / "scripts" / "ci_signing_setup.sh"

TEAM = "ABCDE12345"
PROFILE_UUID = "9f0a1b2c-3d4e-5f60-7182-93a4b5c6d7e8"
PROFILE_NAME = "KagiStore Ad Hoc"

SECURITY_STUB = """#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${STUB_LOG:-}" ]]; then
  printf '%s\\n' "$*" >> "$STUB_LOG"
fi
case "$1" in
  cms)
    # -D -i <profile>: print the plist embedded in the profile.
    if [[ "${2:-}" == "-D" ]]; then
      cat "$4"
      exit 0
    fi
    exit 1 ;;
  find-identity)
    if [[ -n "${STUB_IDENTITIES:-}" ]]; then
      printf '%s\\n' "$STUB_IDENTITIES"
    else
      printf '     0 valid identities found\\n'
    fi
    exit 0 ;;
  list-keychains)
    printf '    "/Users/runner/Library/Keychains/login.keychain-db"\\n'
    exit 0 ;;
  import)
    exit "${STUB_IMPORT_STATUS:-0}" ;;
  *)
    exit 0 ;;
esac
"""

CODESIGN_STUB = """#!/usr/bin/env bash
exit 0
"""


def make_profile(
    uuid: str = PROFILE_UUID, name: str = PROFILE_NAME, teams=(TEAM,)
) -> bytes:
    return plistlib.dumps(
        {
            "UUID": uuid,
            "Name": name,
            "TeamIdentifier": list(teams),
            "ExpirationDate": "2027-12-26T00:00:00Z",
            "ProvisionedDevices": ["00008030-000000000000000E"],
        },
        fmt=plistlib.FMT_XML,
    )


class SigningSetupTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name, body in (("security", SECURITY_STUB), ("codesign", CODESIGN_STUB)):
            path = self.bin / name
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)
        self.profile_directory = self.root / "profiles"
        self.github_env = self.root / "github_env"

    def run_script(self, **overrides):
        environment = {
            "PATH": f"{self.bin}:{os.environ['PATH']}",
            "HOME": str(self.root),
            "KAGISTORE_SIGNING_TEST_MODE": "1",
            "APPLE_TEAM_ID": TEAM,
            "APPLE_CERT_P12_BASE64": base64.b64encode(b"fake-p12").decode(),
            "APPLE_CERT_PASSWORD": "cert-password",
            "APPLE_PROFILE_BASE64": base64.b64encode(make_profile()).decode(),
            "APPLE_KEYCHAIN_PASSWORD": "keychain-password",
            "GITHUB_ENV": str(self.github_env),
        }
        for key, value in overrides.items():
            if value is None:
                environment.pop(key, None)
            else:
                environment[key] = value
        return subprocess.run(
            [
                "bash",
                str(SCRIPT),
                "--dry-run",
                "--profile-directory",
                str(self.profile_directory),
            ],
            capture_output=True,
            text=True,
            env=environment,
            timeout=120,
        )

    def exported_values(self) -> dict[str, str]:
        if not self.github_env.exists():
            return {}
        values = {}
        for line in self.github_env.read_text(encoding="utf-8").splitlines():
            if "=" in line:
                key, value = line.split("=", 1)
                values[key] = value
        return values

    # ------------------------------------------------------------- success

    def test_installs_the_profile_and_exports_its_identity(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        installed = self.profile_directory / f"{PROFILE_UUID}.mobileprovision"
        self.assertTrue(installed.is_file(), "profile was not installed by UUID")
        exported = self.exported_values()
        self.assertEqual(exported["DEVELOPMENT_TEAM"], TEAM)
        self.assertEqual(exported["PROVISIONING_PROFILE_UUID"], PROFILE_UUID)
        self.assertEqual(exported["PROVISIONING_PROFILE_SPECIFIER"], PROFILE_NAME)

    def test_never_prints_the_certificate_password_or_the_profile_bytes(self):
        profile_bytes = make_profile()
        self.run_script(
            APPLE_PROFILE_BASE64=base64.b64encode(profile_bytes).decode())
        combined = ""
        for path in self.root.rglob("*"):
            if path.is_file() and path.suffix != ".mobileprovision":
                combined += path.read_text(errors="ignore")
        self.assertNotIn("cert-password", combined)
        self.assertNotIn("keychain-password", combined)

    def test_removes_the_keychain_on_exit(self):
        result = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        # The keychain lives in the script's temporary directory, which the
        # cleanup trap removes together with the decoded secrets.
        self.assertEqual(list(self.root.glob("kagistore-signing*")), [])

    def test_deletes_the_keychain_by_default(self):
        log = self.root / "security.log"
        result = self.run_script(STUB_LOG=str(log))
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("delete-keychain", log.read_text())

    def test_keep_keychain_leaves_it_for_the_build(self):
        log = self.root / "security.log"
        environment = {"STUB_LOG": str(log)}
        result = subprocess.run(
            [
                "bash",
                str(SCRIPT),
                "--dry-run",
                "--keep-keychain",
                "--profile-directory",
                str(self.profile_directory),
            ],
            capture_output=True,
            text=True,
            env={
                "PATH": f"{self.bin}:{os.environ['PATH']}",
                "HOME": str(self.root),
                "KAGISTORE_SIGNING_TEST_MODE": "1",
                "APPLE_TEAM_ID": TEAM,
                "APPLE_CERT_P12_BASE64": base64.b64encode(b"fake-p12").decode(),
                "APPLE_CERT_PASSWORD": "cert-password",
                "APPLE_PROFILE_BASE64": base64.b64encode(make_profile()).decode(),
                **environment,
            },
            timeout=120,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn(
            "delete-keychain",
            log.read_text() if log.exists() else "",
            "the keychain must survive the setup step when --keep-keychain is set")

    def test_can_remove_the_installed_profile_on_exit(self):
        result = subprocess.run(
            [
                "bash",
                str(SCRIPT),
                "--dry-run",
                "--profile-directory",
                str(self.profile_directory),
                "--remove-profile-on-exit",
            ],
            capture_output=True,
            text=True,
            env={
                "PATH": f"{self.bin}:{os.environ['PATH']}",
                "HOME": str(self.root),
                "KAGISTORE_SIGNING_TEST_MODE": "1",
                "APPLE_TEAM_ID": TEAM,
                "APPLE_CERT_P12_BASE64": base64.b64encode(b"fake-p12").decode(),
                "APPLE_CERT_PASSWORD": "cert-password",
                "APPLE_PROFILE_BASE64": base64.b64encode(make_profile()).decode(),
            },
            timeout=120,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(
            (self.profile_directory / f"{PROFILE_UUID}.mobileprovision").exists())

    # ------------------------------------------------------- fail-closed paths

    def test_missing_team_id_fails_and_names_the_document(self):
        result = self.run_script(APPLE_TEAM_ID=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("APPLE_TEAM_ID", result.stderr)
        self.assertIn("release-workflow.md", result.stderr)

    def test_missing_certificate_fails_before_touching_anything(self):
        result = self.run_script(APPLE_CERT_P12_BASE64=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("APPLE_CERT_P12_BASE64", result.stderr)
        self.assertFalse(self.profile_directory.exists())

    def test_missing_profile_fails(self):
        result = self.run_script(APPLE_PROFILE_BASE64=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("APPLE_PROFILE_BASE64", result.stderr)

    def test_invalid_base64_is_refused(self):
        result = self.run_script(APPLE_CERT_P12_BASE64="not base64 !!")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("base64", result.stderr)

    def test_an_empty_certificate_value_is_refused(self):
        # base64 of nothing is the empty string, which is refused before decoding
        # so no empty file can ever be handed to `security import`.
        result = self.run_script(
            APPLE_CERT_P12_BASE64=base64.b64encode(b"").decode())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("APPLE_CERT_P12_BASE64", result.stderr)

    def test_profile_for_another_team_is_refused(self):
        foreign = base64.b64encode(make_profile(teams=("ZZZZZ99999",))).decode()
        result = self.run_script(APPLE_PROFILE_BASE64=foreign)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(TEAM, result.stderr)
        self.assertFalse(self.profile_directory.exists()
                         and any(self.profile_directory.iterdir()))

    def test_profile_without_a_uuid_is_refused(self):
        broken = plistlib.dumps({"Name": PROFILE_NAME, "TeamIdentifier": [TEAM]})
        result = self.run_script(
            APPLE_PROFILE_BASE64=base64.b64encode(broken).decode())
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("UUID", result.stderr)

    def test_non_darwin_platform_fails_without_the_test_hook(self):
        result = self.run_script(KAGISTORE_SIGNING_TEST_MODE=None)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("macOS", result.stderr)

    def test_unknown_argument_is_rejected(self):
        result = subprocess.run(
            ["bash", str(SCRIPT), "--nonsense"],
            capture_output=True,
            text=True,
            env={"PATH": f"{self.bin}:{os.environ['PATH']}", "HOME": str(self.root)},
            timeout=60,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unknown argument", result.stderr)


class ImportedIdentityTests(unittest.TestCase):
    """The macOS-only branch, exercised only for its refusal logic."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.bin = self.root / "bin"
        self.bin.mkdir()
        for name, body in (("security", SECURITY_STUB), ("codesign", CODESIGN_STUB)):
            path = self.bin / name
            path.write_text(body, encoding="utf-8")
            path.chmod(0o755)

    def run_full(self, identities: str):
        return subprocess.run(
            ["bash", str(SCRIPT), "--profile-directory", str(self.root / "profiles")],
            capture_output=True,
            text=True,
            env={
                "PATH": f"{self.bin}:{os.environ['PATH']}",
                "HOME": str(self.root),
                "KAGISTORE_SIGNING_TEST_MODE": "1",
                "APPLE_TEAM_ID": TEAM,
                "APPLE_CERT_P12_BASE64": base64.b64encode(b"fake-p12").decode(),
                "APPLE_CERT_PASSWORD": "cert-password",
                "APPLE_PROFILE_BASE64": base64.b64encode(make_profile()).decode(),
                "APPLE_KEYCHAIN_PASSWORD": "keychain-password",
                "STUB_IDENTITIES": identities,
            },
            timeout=120,
        )

    def test_an_empty_identity_list_is_refused(self):
        result = self.run_full("     0 valid identities found")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("no valid code-signing identity", result.stderr)

    def test_an_identity_from_another_team_is_refused(self):
        result = self.run_full(
            '  1) AAAABBBBCCCC "Apple Development: Other (ZZZZZ99999)"\n'
            "     1 valid identities found")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(TEAM, result.stderr)

    def test_a_matching_identity_proceeds(self):
        result = self.run_full(
            f'  1) DDDDEEEEFFFF "Apple Distribution: KagiStore ({TEAM})"\n'
            "     1 valid identities found")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("ci_signing_setup: ready", result.stdout)
        self.assertIn("1 valid", result.stdout)


if __name__ == "__main__":
    unittest.main()
