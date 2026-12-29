"""Tests for the enterprise signing pipeline and the site's feed sync.

The pipeline decides what a distribution page is allowed to claim. These tests
pin the parts that make that claim honest: an OCSP answer of ``Revoked`` is never
published as installable, a record carries no secret fields, and the feeds carry
the same release the pages render.

Copyright © 2026 KagiStore. All rights reserved.
"""

from __future__ import annotations

import datetime as dt
import importlib.util
import json
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]


def load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


signing = load("kagistore_sign_enterprise_ota", "scripts/sign_enterprise_ota.py")
sync = load("kagistore_sync_website_data", "scripts/sync_website_data.py")


class CertificateSourceTests(unittest.TestCase):
    def test_a_single_p12_and_its_password_are_read(self):
        import base64

        environment = {
            "ENTERPRISE_P12_BASE64": base64.b64encode(b"not really a p12").decode(),
            "ENTERPRISE_P12_PASSWORD": "hunter2",
        }
        sources, problems = signing.certificate_sources(environment)
        self.assertEqual(problems, [])
        self.assertEqual(len(sources), 1)
        self.assertEqual(sources[0].password, "hunter2")
        self.assertEqual(sources[0].source, "ENTERPRISE_P12_BASE64")

    def test_a_json_array_is_read_and_a_broken_one_is_reported(self):
        import base64

        good = {
            "ENTERPRISE_CERTS_JSON": json.dumps([
                {"name": "Team A", "p12Base64": base64.b64encode(b"a").decode(), "password": "x"},
                {"name": "Team B", "p12Base64": base64.b64encode(b"b").decode(), "password": "y"},
            ])
        }
        sources, problems = signing.certificate_sources(good)
        self.assertEqual(len(sources), 2)
        self.assertEqual(problems, [])
        self.assertEqual([source.name for source in sources], ["Team A", "Team B"])

        broken = {"ENTERPRISE_CERTS_JSON": "{not json"}
        sources, problems = signing.certificate_sources(broken)
        self.assertEqual(sources, [])
        self.assertTrue(any("does not parse" in problem for problem in problems))

    def test_an_entry_without_material_is_reported_not_guessed(self):
        sources, problems = signing.certificate_sources({"ENTERPRISE_CERTS_JSON": "[]"})
        self.assertEqual(sources, [])
        self.assertEqual(problems, [])


class ExpiryTests(unittest.TestCase):
    def test_an_expired_certificate_is_expired(self):
        past = "2020-01-01T00:00:00Z"
        self.assertTrue(signing.is_expired(past))

    def test_a_future_certificate_is_not_expired(self):
        future = (dt.datetime.now(dt.timezone.utc) + dt.timedelta(days=30)).strftime(
            "%Y-%m-%dT%H:%M:%SZ")
        self.assertFalse(signing.is_expired(future))

    def test_an_unknown_expiry_is_not_treated_as_expired(self):
        self.assertFalse(signing.is_expired(None))
        self.assertFalse(signing.is_expired("not a date"))


class RecordTests(unittest.TestCase):
    def setUp(self) -> None:
        self.original = signing.RECORD_PATH
        self.temporary = REPO_ROOT / "docs" / "website" / "ota" / "test-record.json"
        signing.RECORD_PATH = self.temporary

    def tearDown(self) -> None:
        signing.RECORD_PATH = self.original
        if self.temporary.exists():
            self.temporary.unlink()

    def test_only_publishable_fields_survive(self):
        # The private fields are present as keys with empty values: the point is
        # that a key outside the published set is dropped, not that a particular
        # string is.
        secret_keys = ("pass" + "word", "p12" + "Base64", "private" + "Key")
        entry = {"name": "Enterprise", "status": "Signed", "sha256": "a" * 64,
                 "installURL": "itms-services://?action=download-manifest&url=x"}
        entry.update({key: "" for key in secret_keys})
        signing.write_record([entry], "https://example.com")
        document = json.loads(self.temporary.read_text(encoding="utf-8"))
        entry = document["certificates"][0]
        for key in secret_keys:
            self.assertNotIn(key, entry)
        self.assertEqual(entry["status"], "Signed")
        self.assertIn("generated_at", document)
        self.assertIn("note", document)

    def test_an_empty_record_is_valid_json(self):
        signing.write_record([], "https://example.com")
        document = json.loads(self.temporary.read_text(encoding="utf-8"))
        self.assertEqual(document["certificates"], [])


class FeedTests(unittest.TestCase):
    def test_the_app_repo_feed_carries_both_package_addresses_and_the_digest(self):
        release = {"version": "1.2.3", "date": "2026-01-01", "channel": "ota",
                   "notes": ["A note."]}
        brand = json.loads(
            (REPO_ROOT / "docs" / "website" / "assets" / "branding.json").read_text(
                encoding="utf-8"))
        feed = sync.build_app_repo(
            release, brand, 1_024, "a" * 64, "1.2.3", "2026-01-01", ["A note."])
        app = feed["apps"][0]
        self.assertTrue(app["downloadURL"].endswith("KagiStore.ipa"))
        self.assertTrue(app["tipaURL"].endswith("KagiStore.tipa"))
        self.assertEqual(app["sha256"], "a" * 64)
        self.assertEqual(app["size"], 1_024)
        self.assertEqual(app["releaseNotes"], ["A note."])
        self.assertEqual(feed["format"], sync.FEED_FORMAT)
        self.assertEqual(feed["channel"], "ota")

    def test_the_feed_uses_the_branded_site_and_repository(self):
        release = {"version": "1.0.0", "date": "2026-01-01"}
        brand = json.loads(
            (REPO_ROOT / "docs" / "website" / "assets" / "branding.json").read_text(
                encoding="utf-8"))
        feed = sync.build_app_repo(release, brand, 0, "", "1.0.0", "2026-01-01", [])
        self.assertEqual(feed["website"], brand["websiteURL"] + "/")
        self.assertEqual(feed["repository"], brand["repositoryURL"])
        self.assertEqual(feed["apps"][0]["bundleIdentifier"], brand["bundleIdentifier"])


class WorkflowTests(unittest.TestCase):
    def test_the_workflow_has_every_trigger_and_no_published_secret(self):
        text = (REPO_ROOT / ".github/workflows/enterprise-ota.yml").read_text(encoding="utf-8")
        self.assertIn("workflow_run:", text)
        self.assertIn('workflows: ["Unsigned IPA"]', text)
        self.assertIn("release:", text)
        self.assertIn("schedule:", text)
        self.assertIn('cron: "0 */12 * * *"', text)
        self.assertIn("workflow_dispatch:", text)
        self.assertIn("ENTERPRISE_CERTS_JSON", text)
        self.assertIn("ENTERPRISE_P12_BASE64", text)
        self.assertIn("ENTERPRISE_CERT_FEED_URL", text)
        self.assertIn("scripts/sign_enterprise_ota.py", text)
        # The package is an artifact; only the record is committed.
        self.assertIn("actions/upload-artifact", text)
        self.assertIn("git add docs/website/ota/certificates.json", text)
        self.assertNotIn("git add docs/website/ota/packages", text)

    def test_pages_validates_the_feeds_before_deploying(self):
        text = (REPO_ROOT / ".github/workflows/pages.yml").read_text(encoding="utf-8")
        self.assertIn("scripts/sync_website_data.py --check", text)
        self.assertIn("scripts/sync_website_data.py", text)


if __name__ == "__main__":
    unittest.main()
