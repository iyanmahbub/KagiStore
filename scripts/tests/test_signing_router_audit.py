"""Contract tests for the signing router defaults and the remedy surfacing.

Swift is read as text; these pin the default that must not move (fallback off), the
absence of an upload path, and the guards from earlier stages that must still stand.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
CONFIG = KIT / "Signing" / "Contracts" / "SigningConfiguration.swift"
ROUTER = KIT / "Signing" / "Contracts" / "SigningPipelineAdapter.swift"
PIPELINE_ADAPTER = KIT / "Signing" / "Contracts" / "CodeSignerPipelineAdapter.swift"
REMEDY = KIT / "Signing" / "Contracts" / "SigningFailureRemedy.swift"
SELECTOR = KIT / "Signing" / "Orchestration" / "SignerSelector.swift"
SIGNING_STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift"
CERT_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Certificates" / "CertificatesView.swift"


class SigningAuditTests(unittest.TestCase):
    def test_fallback_is_off_in_the_configuration_default(self) -> None:
        self.assertIn("allowFallback: Bool = false", CONFIG.read_text(encoding="utf-8"))

    def test_the_router_does_not_fall_back_unless_asked(self) -> None:
        source = ROUTER.read_text(encoding="utf-8")
        self.assertIn("allowFallback: Bool = false", source)
        self.assertIn("guard allowFallback else {", source)
        self.assertLess(source.index("guard allowFallback else {"),
                        source.index("for adapter in capable {"))

    def test_the_store_default_is_off_with_a_per_call_opt_in(self) -> None:
        source = SIGNING_STORE.read_text(encoding="utf-8")
        self.assertIn("var allowPipelineFallback = false", source)
        self.assertIn("let fallback = allowFallback ?? allowPipelineFallback", source)

    def test_the_runtime_selector_treats_fallback_as_pre_execution_only(self) -> None:
        source = SELECTOR.read_text(encoding="utf-8")
        self.assertIn("Runtime fallback is disabled", source)
        self.assertIn("guard configuration.allowFallback else {", source)

    def test_no_signing_path_uploads_credentials(self) -> None:
        for path in (ROUTER, PIPELINE_ADAPTER, REMEDY, SIGNING_STORE):
            source = path.read_text(encoding="utf-8")
            for forbidden in ("URLSession", "upload", "api_key", "Authorization:"):
                self.assertNotIn(forbidden, source, f"{path.name} contains {forbidden}")

    def test_a_failure_records_reason_and_remedy(self) -> None:
        source = SIGNING_STORE.read_text(encoding="utf-8")
        self.assertIn("lastRemedy = SigningFailureRemedy.guidance(for: error.localizedDescription)",
                      source)
        self.assertIn('pipelineDiagnostics.append("next step: " + lastRemedy)', source)

    def test_the_certificate_screen_keeps_the_reason_verbatim(self) -> None:
        source = CERT_VIEW.read_text(encoding="utf-8")
        self.assertIn("SigningFailureRemedy.guidance(for: signingStore.lastError ?? \"\")", source)
        self.assertIn('Text(signingStore.lastError ?? "")', source)

    def test_no_invented_advice_for_unknown_failures(self) -> None:
        source = REMEDY.read_text(encoding="utf-8")
        self.assertIn("return nil", source)
        self.assertIn("public static func guidance(for message: String) -> String?", source)


class EarlierStageGuardTests(unittest.TestCase):
    def test_the_digest_gate_is_still_fail_closed(self) -> None:
        policy = (KIT / "Downloads" / "Admission" / "DownloadIntegrityPolicy.swift").read_text(
            encoding="utf-8")
        self.assertIn("return .refused(.digestMissing)", policy)

    def test_the_refusal_rows_are_still_there(self) -> None:
        store = (REPO_ROOT / "KagiStore" / "App" / "State" / "SourceStore.swift").read_text(
            encoding="utf-8")
        self.assertIn("downloadRefusals", store)
        self.assertIn("sourceReadiness", store)
        view = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Sources"
                / "SourcesView.swift").read_text(encoding="utf-8")
        self.assertIn('Text("Not downloaded")', view)

    def test_the_catalog_badge_is_still_wired_for_both_catalogs(self) -> None:
        row = (REPO_ROOT / "KagiStore" / "Features" / "Store" / "Today"
               / "StoreComponents.swift").read_text(encoding="utf-8")
        self.assertIn("entry.verificationBadge", row)
        for path in ("KagiStore/Features/Store/Apps/AppsCatalogView.swift",
                     "KagiStore/Features/Games/GamesCatalogView.swift"):
            self.assertIn("StoreAppRow(entry: entry)",
                          (REPO_ROOT / path).read_text(encoding="utf-8"))

    def test_the_management_resolver_was_not_given_new_cases(self) -> None:
        source = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                  / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        self.assertNotIn("digestUnpublished", source)
        self.assertNotIn("noSha256", source)


if __name__ == "__main__":
    unittest.main()
