from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_staged", ROOT / "scripts" / "check_staged.py")
checker = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(checker)


class StagedContentPolicyTests(unittest.TestCase):
    def test_python_test_fixtures_allow_synthetic_password_examples(self) -> None:
        self.assertEqual(
            checker.patterns_for_path("scripts/tests/test_release_metadata.py"),
            checker.PATTERNS[:3],
        )

    def test_app_and_production_sources_use_all_credential_patterns(self) -> None:
        self.assertEqual(
            checker.patterns_for_path("KagiStore/Accounts/AccountStore.swift"),
            checker.PATTERNS,
        )

    def test_test_fixtures_still_reject_private_key_material(self) -> None:
        marker = b"-----BEGIN RSA " + b"PRIVATE KEY-----"
        self.assertIsNotNone(checker.patterns_for_path("scripts/tests/test_fixture.py")[0].search(marker))

    def test_test_fixtures_still_reject_github_tokens(self) -> None:
        marker = b"ghp_" + b"A" * 24
        self.assertIsNotNone(checker.patterns_for_path("scripts/tests/test_fixture.py")[2].search(marker))


if __name__ == "__main__":
    unittest.main()
