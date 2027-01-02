"""Contract tests for the unified installation engine.

Swift is read as text. These pin the structure that the design rests on — eight
stages, three environments, four provider states, a plan that refuses an
unmeasured package, and exactly one path to "installed" — plus the guards that
earlier units established.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
ENGINE = KIT / "Installation" / "InstallationService" / "UnifiedInstallEngine.swift"
STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "FirstInstallationStore.swift"
TESTS = (REPO_ROOT / "KagiStoreKit" / "Tests" / "Installation"
         / "UnifiedInstallEngineTests.swift")
STAGES = ["bootstrap", "pairing", "transport", "authentication", "signing",
          "installation", "verification", "recovery"]


class EngineStructureTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = ENGINE.read_text(encoding="utf-8")

    def test_all_eight_stages_exist(self) -> None:
        for stage in STAGES:
            self.assertIn(f"    case {stage}\n", self.source, stage)

    def test_three_execution_environments_exist(self) -> None:
        for environment in ("computerless", "computerAssisted", "computerBased"):
            self.assertIn(f"    case {environment}\n", self.source)

    def test_a_provider_states_what_it_can_do(self) -> None:
        self.assertIn("public protocol InstallProvider: Sendable", self.source)
        self.assertIn("public struct DeclaredInstallProvider: InstallProvider", self.source)
        self.assertIn("case unavailable", self.source)
        self.assertIn("case computerOnce", self.source)
        self.assertIn("case computerAlways", self.source)

    def test_a_stage_with_no_provider_is_unavailable(self) -> None:
        self.assertIn("guard !declared.isEmpty else { return .unavailable }", self.source)

    def test_the_shipped_set_declares_every_stage(self) -> None:
        for stage in STAGES:
            self.assertIn(f"stage: .{stage}", self.source, stage)
        self.assertIn("static var current: InstallProviderSet", self.source)

    def test_the_engine_refuses_an_unmeasured_package(self) -> None:
        self.assertIn("case packageUnmeasured", self.source)
        self.assertIn("return .failure(.packageUnmeasured)", self.source)

    def test_blocked_routes_explain_themselves(self) -> None:
        self.assertIn("case everyRouteBlocked([String])", self.source)
        self.assertIn("case noRouteApplicable", self.source)

    def test_a_computer_based_fallback_needs_a_computer(self) -> None:
        self.assertIn("facts.hasComputer == false", self.source)
        self.assertIn("candidate.environment == .computerBased { return false }", self.source)

    def test_fallback_only_considers_routes_that_need_setup(self) -> None:
        self.assertIn("guard case .needsSetup = candidate.decision else { return false }",
                      self.source)

    def test_obstacles_are_named_by_stage(self) -> None:
        for obstacle in ("missingPairingRecord", "expiredPairingRecord",
                         "transportUnavailable", "twoFactorRejected",
                         "missingSigningIdentity", "missingProfile",
                         "invalidSignature", "unsupportedCapability", "cancelled",
                         "timedOut"):
            self.assertIn(f"case {obstacle}", self.source, obstacle)
        self.assertIn("public var nextSteps: [String]", self.source)


class TruthfulnessTests(unittest.TestCase):
    def setUp(self) -> None:
        self.source = ENGINE.read_text(encoding="utf-8")

    def test_only_one_path_claims_installation(self) -> None:
        self.assertEqual(self.source.count("isInstalled: true"), 1)

    def test_that_path_is_the_device_report(self) -> None:
        index = self.source.index("isInstalled: true")
        branch = self.source[self.source.rindex("case .deviceReported", 0, index):index]
        self.assertIn("deviceReported", branch)
        self.assertIn("device reports", branch)

    def test_handoff_is_explicitly_not_an_installation(self) -> None:
        self.assertIn("case .handedOff(let interface):", self.source)
        block = self.source[self.source.index("case .handedOff(let interface):"):]
        block = block[:block.index("case .deviceReported")]
        self.assertIn("isInstalled: false", block)
        self.assertIn("not an installation", block)

    def test_export_is_not_an_installation(self) -> None:
        block = self.source[self.source.index("case .prepared(let url):"):]
        block = block[:block.index("case .handedOff")]
        self.assertIn("isInstalled: false", block)


class WiringAndGuardTests(unittest.TestCase):
    def test_the_store_plans_through_the_engine(self) -> None:
        source = STORE.read_text(encoding="utf-8")
        self.assertIn("func unifiedPlan(", source)
        self.assertIn("UnifiedInstallEngine(adapters: installMethods, facts: facts)", source)

    def test_the_unit_has_its_own_tests(self) -> None:
        source = TESTS.read_text(encoding="utf-8")
        self.assertGreaterEqual(source.count("func test"), 15)
        for name in ("testAnUnmeasuredPackageIsRefusedBeforeAnyRouteIsOffered",
                     "testOnlyADeviceReportIsInstalled",
                     "testAComputerBasedFallbackIsNotOfferedWithoutAComputer",
                     "testObstaclesNameTheirStageAndNextStep"):
            self.assertIn(name, source)

    def test_digest_gate_is_still_fail_closed(self) -> None:
        policy = (KIT / "Downloads" / "Admission" / "DownloadIntegrityPolicy.swift").read_text(
            encoding="utf-8")
        self.assertIn("return .refused(.digestMissing)", policy)

    def test_signing_fallback_is_still_off(self) -> None:
        self.assertIn("allowFallback: Bool = false",
                      (KIT / "Signing" / "Contracts" / "SigningConfiguration.swift")
                      .read_text(encoding="utf-8"))
        self.assertIn("var allowPipelineFallback = false",
                      (REPO_ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift")
                      .read_text(encoding="utf-8"))

    def test_remedies_and_container_disclosure_survive(self) -> None:
        self.assertTrue((KIT / "Signing" / "Contracts" / "SigningFailureRemedy.swift").exists())
        self.assertTrue((KIT / "Accounts" / "Sessions" / "AccountFailureRemedy.swift").exists())
        self.assertIn("supportsGuestExecution = false",
                      (KIT / "OnDevice" / "GuestContainers" / "ContainerIsolation.swift")
                      .read_text(encoding="utf-8"))

    def test_the_management_resolver_has_no_new_cases(self) -> None:
        source = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                  / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        for forbidden in ("case unified", "case computerless", "case awaitingDeviceEvidence"):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
