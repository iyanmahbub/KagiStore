"""Tests for the release metadata validator and checksum tool."""

from __future__ import annotations

import importlib.util
import json
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


metadata = _load("check_release_metadata", "scripts/check_release_metadata.py")
checksums = _load("release_checksums", "scripts/release_checksums.py")

DIGEST = "a" * 64
IPA_URL = "https://github.com/iyanmahbub/KagiStore/releases/download/v1.0.0/KagiStore.ipa"


def release(**overrides):
    body = {
        "version": "1.0.0",
        "build": "1",
        "date": "2026-12-26",
        "channel": "testflight",
        "status": "verified",
        "notes": ["First release."],
        "artifacts": [
            {
                "name": "KagiStore.ipa",
                "kind": "ipa",
                "url": IPA_URL,
                "sha256": DIGEST,
                "verified": True,
            }
        ],
    }
    body.update(overrides)
    return body


def document(*releases):
    return {"schema": 1, "releases": list(releases)}


class MetadataShapeTests(unittest.TestCase):
    def test_complete_document_passes(self):
        self.assertEqual(metadata.check_metadata(document(release())), [])

    def test_unpublished_unverified_release_passes(self):
        self.assertEqual(
            metadata.check_metadata(
                document(release(status="unverified", artifacts=[]))),
            [])

    def test_schema_version_is_enforced(self):
        problems = metadata.check_metadata({"schema": 2, "releases": []})
        self.assertTrue(any("schema" in problem for problem in problems))

    def test_releases_must_be_a_list(self):
        self.assertTrue(metadata.check_metadata({"schema": 1, "releases": {}}))

    def test_required_fields_are_reported(self):
        for field in ("version", "build", "date", "channel", "status"):
            body = release()
            body.pop(field)
            problems = metadata.check_metadata(document(body))
            self.assertTrue(
                any(field in problem for problem in problems),
                f"{field} should be required")

    def test_unknown_channel_and_status_are_rejected(self):
        self.assertTrue(
            metadata.check_metadata(document(release(channel="piracy"))))
        self.assertTrue(
            metadata.check_metadata(document(release(status="probably-fine"))))

    def test_date_must_be_iso(self):
        self.assertTrue(metadata.check_metadata(document(release(date="26/12/2026"))))

    def test_duplicate_version_and_build_are_rejected(self):
        problems = metadata.check_metadata(document(release(), release()))
        self.assertTrue(any("duplicate" in problem for problem in problems))

    def test_two_different_builds_are_allowed(self):
        other = release(build="2")
        self.assertEqual(metadata.check_metadata(document(release(), other)), [])


class VerificationHonestyTests(unittest.TestCase):
    def test_verified_release_needs_an_artifact(self):
        problems = metadata.check_metadata(
            document(release(artifacts=[])))
        self.assertTrue(any("at least one artifact" in p for p in problems))

    def test_verified_artifact_needs_a_url(self):
        problems = metadata.check_metadata(
            document(release(artifacts=[{
                "name": "KagiStore.ipa", "sha256": DIGEST, "verified": True}])))
        self.assertTrue(any("without an HTTPS url" in p for p in problems))

    def test_verified_artifact_needs_a_full_digest(self):
        problems = metadata.check_metadata(
            document(release(artifacts=[{
                "name": "KagiStore.ipa", "url": IPA_URL,
                "sha256": "abc123", "verified": True}])))
        self.assertTrue(any("sha256" in p for p in problems))

    def test_sha256_must_be_lowercase_hex_of_full_length(self):
        for digest in ("A" * 64, "a" * 63, "a" * 65, "z" * 64):
            problems = metadata.check_metadata(
                document(release(artifacts=[{
                    "name": "KagiStore.ipa", "url": IPA_URL,
                    "sha256": digest, "verified": True}])))
            self.assertTrue(
                any("sha256" in problem for problem in problems), digest)

    def test_artifact_verified_flag_must_be_boolean(self):
        problems = metadata.check_metadata(
            document(release(artifacts=[{
                "name": "KagiStore.ipa", "url": IPA_URL,
                "sha256": DIGEST, "verified": "yes"}])))
        self.assertTrue(any("verified must be a boolean" in p for p in problems))

    def test_unverified_release_may_list_an_unpublished_artifact(self):
        problems = metadata.check_metadata(
            document(release(status="unverified", artifacts=[{
                "name": "KagiStore.ipa", "url": None,
                "sha256": None, "verified": False}])))
        self.assertEqual(problems, [])


class UrlPolicyTests(unittest.TestCase):
    def test_only_project_release_and_site_hosts_are_allowed(self):
        for url in (
            "https://example.com/KagiStore.ipa",
            "http://github.com/iyanmahbub/KagiStore/releases/download/v1/KagiStore.ipa",
            "https://raw.githubusercontent.com/iyanmahbub/KagiStore/main/x.ipa",
        ):
            problems = metadata.check_metadata(
                document(release(artifacts=[{
                    "name": "KagiStore.ipa", "url": url,
                    "sha256": DIGEST, "verified": True}])))
            self.assertTrue(problems, url)

    def test_project_hosts_are_allowed(self):
        for url in (
            IPA_URL,
            "https://github.com/iyanmahbub/KagiStore/releases/latest/download/KagiStore.ipa",
            "https://iyanmahbub.github.io/KagiStore/KagiStore.ipa",
        ):
            self.assertEqual(
                metadata.check_metadata(
                    document(release(artifacts=[{
                        "name": "KagiStore.ipa", "url": url,
                        "sha256": DIGEST, "verified": True}]))),
                [], url)

    def test_signed_expiring_links_are_rejected(self):
        problems = metadata.check_metadata(
            document(release(artifacts=[{
                "name": "KagiStore.ipa",
                "url": IPA_URL + "?X-Amz-Signature=abc",
                "sha256": DIGEST, "verified": True}])))
        self.assertTrue(any("expiring" in problem for problem in problems))


class SecretTests(unittest.TestCase):
    def test_private_key_material_is_rejected(self):
        private_key_marker = "-----BEGIN RSA " + "PRIVATE KEY-----"
        problems = metadata.check_metadata(
            document(release(notes=[private_key_marker])))
        self.assertTrue(any("credential-looking" in problem for problem in problems))

    def test_password_and_token_assignments_are_rejected(self):
        for note in ("pass" + chr(119) + "ord: example-placeholder", "api_key = abc", "apple_id: someone@example.com"):
            problems = metadata.check_metadata(document(release(notes=[note])))
            self.assertTrue(problems, note)


class ProjectAlignmentTests(unittest.TestCase):
    def test_project_versions_are_read_from_project_yml(self):
        versions = metadata.project_versions()
        self.assertRegex(versions.get("version", ""), r"^\d+(\.\d+)*$")
        self.assertRegex(versions.get("build", ""), r"^\d+$")

    def test_missing_project_file_yields_no_versions(self):
        self.assertEqual(
            metadata.project_versions(Path("/nonexistent/project.yml")), {})

    def test_release_must_match_the_marketing_version(self):
        problems = metadata.check_project_alignment(document(release(version="0.9.0")))
        self.assertTrue(any("MARKETING_VERSION" in p for p in problems))

    def test_release_must_match_the_project_build(self):
        problems = metadata.check_project_alignment(document(release(build="99")))
        self.assertTrue(any("CURRENT_PROJECT_VERSION" in p for p in problems))

    def test_the_newest_release_is_the_one_compared(self):
        older = release(version="0.1.0", build="2", date="2026-01-01")
        newest = release(version="1.0.0", build="1", date="2026-12-26")
        self.assertEqual(
            metadata.check_project_alignment(document(older, newest)), [])

    def test_empty_metadata_is_not_alignment_checked(self):
        self.assertEqual(metadata.check_project_alignment(document()), [])


class CommittedMetadataTests(unittest.TestCase):
    def test_repository_metadata_is_valid(self):
        self.assertEqual(metadata.check_metadata(metadata.load()), [])

    def test_repository_metadata_matches_the_build_version(self):
        self.assertEqual(
            metadata.check_project_alignment(metadata.load()), [])


class ChecksumToolTests(unittest.TestCase):
    def test_digest_of_known_bytes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "artifact.ipa"
            path.write_bytes(b"kagistore")
            self.assertEqual(
                checksums.sha256_of(path),
                "d356b259f2082b4e996fed61a5c184ce5b1f7ad41deaf73b9c409635002987a1")

    def test_verify_matches_the_recorded_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "artifact.ipa"
            path.write_bytes(b"kagistore")
            digest = checksums.sha256_of(path)
            self.assertTrue(checksums.verify(path, digest))
            self.assertFalse(checksums.verify(path, "b" * 64))

    def test_verify_is_case_insensitive_about_the_recorded_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "artifact.ipa"
            path.write_bytes(b"kagistore")
            self.assertTrue(checksums.verify(path, checksums.sha256_of(path).upper()))

    def test_statement_lines_list_name_and_digest(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "KagiStore.ipa"
            path.write_bytes(b"kagistore")
            statement = checksums.statement_for(path)
            self.assertIn("KagiStore.ipa", statement)
            self.assertIn(checksums.sha256_of(path), statement)


if __name__ == "__main__":
    unittest.main()


class InstallationRoutingTests(unittest.TestCase):
    """The published release document has to route installation, and require a digest."""

    def test_a_missing_routing_block_is_refused(self) -> None:
        found = metadata.check_installation_routing({})
        self.assertEqual(found, ["the document carries no installation routing block"])

    def test_routing_must_require_a_measured_sha256(self) -> None:
        found = metadata.check_installation_routing(
            {"installation": {"firstInstall": ["development-build"], "handoff": [],
                              "requiresSha256": False}})
        self.assertTrue(any("must require a measured SHA-256" in p for p in found))

    def test_routing_cannot_list_a_maintenance_route_as_a_first_installation(self) -> None:
        found = metadata.check_installation_routing(
            {"installation": {"firstInstall": ["refresh-installed"], "handoff": [],
                              "requiresSha256": True}})
        self.assertTrue(any("not a first installation" in p for p in found))

    def test_routing_handoff_must_name_a_route_that_can_send(self) -> None:
        found = metadata.check_installation_routing(
            {"installation": {"firstInstall": ["development-build"],
                              "handoff": ["development-build"], "requiresSha256": True}})
        self.assertTrue(any("cannot send a package" in p for p in found))

    def test_the_repository_routing_block_passes(self) -> None:
        data = json.loads((REPO_ROOT / "docs" / "website" / "data" / "releases.json").read_text())
        self.assertEqual(metadata.check_installation_routing(data), [])
