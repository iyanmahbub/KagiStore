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

    def test_a_refusal_names_the_way_forward(self) -> None:
        self.assertIn("public var remedy: String", self.policy)
        self.assertIn("Ask the source to publish a SHA-256", self.policy)

    def test_the_downloads_list_can_explain_the_refusal_it_did_not_cause(self) -> None:
        explainer = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation"
                     / "Diagnostics" / "InstallFailureExplainer.swift").read_text(encoding="utf-8")
        self.assertIn('"did not publish a sha-256"', explainer)
        self.assertIn('"is not a sha-256"', explainer)
        self.assertIn("Nothing was transferred", explainer)

    def test_the_store_hands_the_refusal_back_to_the_caller(self) -> None:
        store = (REPO_ROOT / "KagiStore" / "App" / "State" / "DownloadStore.swift").read_text(
            encoding="utf-8")
        self.assertIn(") async -> DownloadIntegrityPolicy.Refusal? {", store)
        self.assertIn("DownloadIntegrityPolicy.standard.verdict(for: request)", store)
        self.assertIn("state: .failed(refusal.detail)", store)
        self.assertIn("return nil\n    }", store)

    def test_the_sources_surface_keeps_the_refusal_visible(self) -> None:
        source_store = (REPO_ROOT / "KagiStore" / "App" / "State" / "SourceStore.swift").read_text(
            encoding="utf-8")
        self.assertIn("struct DownloadRefusal: Identifiable, Equatable", source_store)
        self.assertIn("func noteDownloadRefusal(", source_store)
        self.assertIn("if downloadRefusals.count > 5", source_store)
        view = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources"
                / "SourcesView.swift").read_text(encoding="utf-8")
        self.assertIn("sourceStore.downloadRefusals", view)
        self.assertIn('Text("Not downloaded")', view)
        self.assertIn("sourceStore.dismissDownloadRefusals()", view)

    def test_the_source_page_threads_the_refusal_into_the_source_store(self) -> None:
        details = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "AppDetails"
                   / "AppDetailsView.swift").read_text(encoding="utf-8")
        self.assertIn("let refusal = await downloadStore.enqueueDownload(", details)
        self.assertIn("sourceStore.noteDownloadRefusal(title: app.name, refusal: refusal)",
                      details)

    def test_the_rule_has_its_own_tests(self) -> None:
        source = TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(source.count("func test"), 9)
        self.assertIn("testSourceBackedRequestWithoutDigestIsRefused", source)
        self.assertIn("testPlainUserDownloadProceedsUnverifiedRatherThanFalselyVerified", source)


if __name__ == "__main__":
    unittest.main()
