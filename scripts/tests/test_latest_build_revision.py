from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "check_latest_build_revision",
    ROOT / "scripts" / "check_latest_build_revision.py",
)
checker = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(checker)


class LatestBuildRevisionTests(unittest.TestCase):
    def test_app_source_changes_invalidate_an_in_flight_build(self) -> None:
        self.assertTrue(checker.requires_rebuild([
            "KagiStore/Features/Library/LibraryView.swift",
            "KagiStoreKit/Sources/Signing/SigningEngine.swift",
            "Extensions/PacketTunnel/Provider.swift",
        ]))

    def test_preflight_and_release_note_changes_invalidate_the_gate(self) -> None:
        self.assertTrue(checker.requires_rebuild([
            "scripts/preflight.sh",
            "docs/release-notes/unreleased.json",
        ]))

    def test_test_only_and_documentation_changes_do_not_invalidate_the_ipa(self) -> None:
        self.assertFalse(checker.requires_rebuild([
            "KagiStoreKit/Tests/Signing/SigningEngineTests.swift",
            "scripts/tests/test_ci_workflow.py",
            "docs/engineering/implementation/release-orchestration.md",
            "docs/website/docs.html",
        ]))

    def test_workflow_policy_changes_invalidate_the_build_gate(self) -> None:
        self.assertTrue(checker.requires_rebuild([
            ".github/workflows/unsigned-ipa.yml",
        ]))


if __name__ == "__main__":
    unittest.main()
