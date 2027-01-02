from __future__ import annotations

import importlib.util
import subprocess
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "scripts" / "generate_commit_message.py"
SPEC = importlib.util.spec_from_file_location("generate_commit_message", SCRIPT)
generator = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(generator)


class CommitMessageGenerationTests(unittest.TestCase):
    def test_workflow_changes_get_a_ci_scope(self) -> None:
        self.assertEqual(
            generator.classify([".github/workflows/ci.yml"]),
            ("ci", "workflows", "update automation pipeline"),
        )

    def test_signing_source_changes_get_a_signing_scope(self) -> None:
        self.assertEqual(
            generator.classify(["KagiStoreKit/Sources/Signing/Engine.swift"]),
            ("fix", "signing", "update signing implementation"),
        )

    def test_release_metadata_changes_get_a_release_scope(self) -> None:
        self.assertEqual(
            generator.classify(["docs/release-notes/unreleased.json"]),
            ("docs", "release", "update release notes"),
        )

    def test_staged_file_list_is_read_from_git(self) -> None:
        result = subprocess.CompletedProcess(
            args=["git"], returncode=0,
            stdout=b".github/workflows/ci.yml\0scripts/tests/test_ci_workflow.py\0",
            stderr=b"",
        )
        with patch.object(generator.subprocess, "run", return_value=result):
            self.assertEqual(
                generator.staged_paths(),
                [".github/workflows/ci.yml", "scripts/tests/test_ci_workflow.py"],
            )

    def test_empty_staging_area_is_rejected(self) -> None:
        with patch.object(generator, "staged_paths", return_value=[]):
            self.assertEqual(generator.main(), 2)


if __name__ == "__main__":
    unittest.main()
