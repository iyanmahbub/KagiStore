"""Contract tests for the Phase 3 concrete adapters and the store wiring.

Swift is read as text: nothing here compiles it. What has to hold is narrower than behaviour
and stricter than a wish — the refusals exist, the defaults are the safe ones, and each store
actually reaches for the adapter rather than re-implementing it.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
APP = REPO_ROOT / "KagiStore"

HANDOFF_ADAPTER = KIT / "Installation" / "Adapters" / "PackageHandoffAdapter.swift"
FEED_ADAPTER = KIT / "Sources" / "Adapters" / "SourceClientFeedAdapter.swift"
PIPELINE_ADAPTER = KIT / "Signing" / "Contracts" / "CodeSignerPipelineAdapter.swift"
FIRST_INSTALLATION_STORE = APP / "App" / "State" / "FirstInstallationStore.swift"
TARGET_RESOLVER = APP / "App" / "Environment" / "InstallTargetResolver.swift"
SOURCE_STORE = APP / "App" / "State" / "SourceStore.swift"
SIGNING_STORE = APP / "App" / "State" / "SigningStore.swift"


def text(path: Path) -> str:
    return path.read_text(encoding="utf-8")


class HandoffAdapterTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = text(HANDOFF_ADAPTER)

    def test_it_conforms_to_the_contract(self) -> None:
        self.assertIn("public struct PackageHandoffAdapter: InstallMethodAdapter", self.source)

    def test_a_package_without_a_digest_is_refused(self) -> None:
        self.assertIn("package.sha256?.isEmpty == false else", self.source)
        self.assertIn("not handed to another app", self.source)

    def test_a_first_installation_asks_rather_than_assumes(self) -> None:
        self.assertIn("facts.hasExistingSignerApp else", self.source)
        self.assertIn("whether a signing app is already on this device", self.source)

    def test_an_unknown_signing_fact_is_not_treated_as_a_yes(self) -> None:
        self.assertIn("facts.hasSigningIdentity == true, facts.hasMatchingProfile == true",
                      self.source)
        self.assertIn("a check of what this device currently holds", self.source)
        self.assertNotIn("hasSigningIdentity != false", self.source)

    def test_only_the_routes_this_build_actually_has(self) -> None:
        routes = re.findall(r"route: \.(\w+)", self.source)
        self.assertEqual(sorted(routes),
                         ["exportIPA", "ipswSignInstall", "onDeviceSignerHandoff",
                          "refreshInstalled"])

    def test_no_handoff_claims_installation(self) -> None:
        lowered = self.source.lower()
        self.assertNotIn("isinstalled", lowered)
        self.assertNotIn("installed: true", lowered)

    def test_the_share_sheet_route_is_the_only_first_installation_that_sends(self) -> None:
        standard = self.source[self.source.index("static let standard"):]
        blocks = ["PackageHandoffAdapter(" + block
                  for block in standard.split("PackageHandoffAdapter(")[1:]]
        first = [block for block in blocks if "stage: .first" in block]
        self.assertEqual(len(first), 1, "exactly one route is a first installation")
        self.assertIn("route: .onDeviceSignerHandoff", first[0])
        self.assertIn("sendsPackage: true", first[0])
        for block in blocks:
            if "stage: .subsequent" in block:
                self.assertNotIn("route: .developmentBuild", block)


class FeedAdapterTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = text(FEED_ADAPTER)

    def test_it_conforms_and_reports_freshness(self) -> None:
        self.assertIn("public struct SourceClientFeedAdapter: SourceFeedAdapter", self.source)
        self.assertIn("notModified = entry.fetchedAt < startedAt", self.source)
        self.assertIn("entityTag: entry.etag", self.source)
        self.assertIn("fetchedAt: entry.fetchedAt", self.source)

    def test_it_reuses_the_client_that_owns_the_cache(self) -> None:
        self.assertIn("client.fetchWithStatus(", self.source)
        self.assertNotIn("URLSession", self.source)

    def test_the_body_is_bounded(self) -> None:
        self.assertIn("maximumByteCount", self.source)
        self.assertIn("entry.body.count <= maximumByteCount", self.source)


class PipelineAdapterTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = text(PIPELINE_ADAPTER)

    def test_it_wraps_a_signer_instead_of_copying_it(self) -> None:
        self.assertIn("public struct CodeSignerPipelineAdapter: SigningPipelineAdapter", self.source)
        self.assertIn("try await signer.sign(request)", self.source)

    def test_the_router_is_tried_first_and_the_engines_follow(self) -> None:
        priorities = re.findall(r"case \.(\w+): (\d)", self.source)
        self.assertEqual(
            priorities,
            [("auto", "4"), ("core", "3"), ("standard", "2"), ("native", "1")])


class StoreWiringTests(unittest.TestCase):
    def test_the_first_installation_store_holds_real_adapters(self) -> None:
        source = text(FIRST_INSTALLATION_STORE)
        self.assertIn("let installMethods: [any InstallMethodAdapter]", source)
        self.assertIn("installMethods: [any InstallMethodAdapter] = PackageHandoffAdapter.standard",
                      source)
        self.assertIn("for method in installMethods where method.handoff.sendsPackage", source)
        self.assertIn("handoffVerdicts", source)

    def test_the_target_resolver_refuses_a_route_it_has_no_adapter_for(self) -> None:
        source = text(TARGET_RESOLVER)
        self.assertIn("static func handoffVerdict(", source)
        self.assertIn("return .refused(", source)
        self.assertIn("methods.first(where: { $0.route == route })", source)

    def test_the_source_store_refreshes_through_the_adapter(self) -> None:
        source = text(SOURCE_STORE)
        self.assertIn("SourceClientFeedAdapter(client: client, record: record)", source)
        self.assertIn("await adapter.refresh(entityTag:", source)
        self.assertIn("lastFeedResponses[id] = response", source)

    def test_the_signing_store_keeps_the_fallback_off_by_default(self) -> None:
        source = text(SIGNING_STORE)
        self.assertIn("var allowPipelineFallback = false", source)
        self.assertIn("allowFallback: Bool? = nil", source)
        self.assertIn("let fallback = allowFallback ?? allowPipelineFallback", source)

    def test_the_signing_store_records_why_it_chose_a_pipeline(self) -> None:
        source = text(SIGNING_STORE)
        self.assertIn("pipelineDiagnostics", source)
        self.assertIn("capable pipelines: ", source)
        self.assertIn("signed with ", source)

    def test_the_signing_store_ranks_the_shipped_signers(self) -> None:
        source = text(SIGNING_STORE)
        self.assertIn("[CoreSigner(), StandardSigner(), NativeSigner()]", source)
        self.assertIn("CodeSignerPipelineAdapter.router(signers: pipelineSigners)", source)


if __name__ == "__main__":
    unittest.main()
