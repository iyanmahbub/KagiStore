"""Contract tests for the download integrity gate.

Swift is read as text; these check that the refusal exists where it has to and that the
queue consults it before it moves a byte, not that the digest arithmetic runs.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
POLICY = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Downloads" / "Admission"
          / "DownloadIntegrityPolicy.swift")
MANAGER = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Downloads" / "Queue"
           / "DownloadManager.swift")
TESTS = (REPO_ROOT / "KagiStoreKit" / "Tests" / "Downloads"
         / "DownloadIntegrityPolicyTests.swift")


class DownloadIntegrityTests(unittest.TestCase):
    def setUp(self) -> None:
        self.policy = POLICY.read_text(encoding="utf-8")
        self.manager = MANAGER.read_text(encoding="utf-8")

    def test_the_gate_is_a_value_with_no_bytes_to_touch(self) -> None:
        self.assertIn("public struct DownloadIntegrityPolicy: Sendable", self.policy)
        self.assertIn("public func verdict(", self.policy)
        for forbidden in ("URLSession", "FileHandle", "Task {"):
            self.assertNotIn(forbidden, self.policy)

    def test_a_source_row_without_a_digest_is_refused(self) -> None:
        self.assertIn("case .digestRequired:", self.policy)
        self.assertIn("return .refused(.digestMissing)", self.policy)
        self.assertIn("did not publish a SHA-256", self.policy)

    def test_a_malformed_digest_is_refused_too(self) -> None:
        self.assertIn("case digestMalformed(String)", self.policy)
        self.assertIn("value.count == 64", self.policy)
        self.assertIn("return .refused(.digestMalformed(raw))", self.policy)

    def test_the_requirement_comes_from_provenance(self) -> None:
        self.assertIn("request.sourceProvenance != nil || request.releaseChannel != nil",
                      self.policy)
        self.assertIn("request.expectedBundleIdentifier != nil", self.policy)

    def test_a_plain_download_is_admitted_but_not_called_verified(self) -> None:
        self.assertIn("case .digestOptional:", self.policy)
        self.assertIn("return .admitted(checksum: nil)", self.policy)
        self.assertIn("willBeVerified", self.policy)

    def test_the_queue_asks_before_it_moves_a_byte(self) -> None:
        self.assertLess(
            self.manager.index("DownloadIntegrityPolicy.standard.verdict(for: request)"),
            self.manager.index("jobs[request.id] = Job(\n            request: request, state: .queued"))
        self.assertIn("state: .failed(refusal.detail)", self.manager)

    def test_the_refused_row_is_visible_rather_than_dropped(self) -> None:
        self.assertIn("if !order.contains(request.id) {\n                order.append(request.id)",
                      self.manager)

    def test_the_matching_check_still_runs_on_arrival(self) -> None:
        self.assertIn("if let expectedChecksum = request.expectedChecksum {", self.manager)
        self.assertIn("guard actual.lowercased() == expectedChecksum.lowercased() else {",
                      self.manager)

    def test_the_rule_has_its_own_tests(self) -> None:
        source = TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(source.count("func test"), 9)
        self.assertIn("testSourceBackedRequestWithoutDigestIsRefused", source)
        self.assertIn("testPlainUserDownloadProceedsUnverifiedRatherThanFalselyVerified", source)


if __name__ == "__main__":
    unittest.main()
