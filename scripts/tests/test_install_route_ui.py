"""Contract tests for the route-plan UI, device evidence and recovery wiring.

Swift is read as text. These pin what the screen may claim, what the engine
decides, and that the device listing is the only path to an installed result.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources"
ENGINE = KIT / "Installation" / "InstallationService" / "UnifiedInstallEngine.swift"
EVIDENCE = KIT / "Installation" / "InstallationService" / "DeviceInstallEvidence.swift"
SECTION = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "InstallRoutePlanSection.swift"
VIEW = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "InstallationView.swift"
STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "FirstInstallationStore.swift"
LIBRARY = REPO_ROOT / "KagiStore" / "App" / "State" / "LibraryStore.swift"
CI = REPO_ROOT / ".github" / "workflows" / "ci.yml"


class RouteCardTests(unittest.TestCase):
    def setUp(self) -> None:
        self.section = SECTION.read_text(encoding="utf-8")

    def test_every_decision_state_is_rendered(self) -> None:
        for case in ("case .ready", "case .needsSetup", "case .unsupported", "case .refused"):
            self.assertIn(case, self.section)

    def test_the_environment_is_shown_for_each_route(self) -> None:
        self.assertIn("assessment.environment.title", self.section)
        self.assertIn('"No computer"', self.section)
        self.assertIn('"One computer step"', self.section)
        self.assertIn('"With a computer"', self.section)

    def test_the_engine_remedy_is_shown_verbatim(self) -> None:
        self.assertIn("assessment.remedy", self.section)
        self.assertIn("Text(remedy)", self.section)

    def test_the_plan_shows_selection_stages_and_fallbacks(self) -> None:
        self.assertIn("plan.chosen.route.rawValue", self.section)
        self.assertIn("plan.stages", self.section)
        self.assertIn("plan.fallbacks", self.section)
        self.assertIn("refusal.explanation", self.section)

    def test_recovery_comes_from_the_plan_stages(self) -> None:
        self.assertIn("InstallObstacle.obstacles(for: plan.stages)", self.section)
        self.assertIn("obstacle.nextSteps", self.section)

    def test_the_footer_denies_handoff_as_installation(self) -> None:
        self.assertIn("is not an installation", self.section)
        self.assertIn("device report that names the app", self.section)

    def test_the_section_is_part_of_the_existing_screen(self) -> None:
        view = VIEW.read_text(encoding="utf-8")
        self.assertIn("InstallationView", view)
        self.assertIn("InstallRoutePlanSection()", view)
        self.assertIn("FirstInstallationSection()", view)


class StoreIntegrationTests(unittest.TestCase):
    def test_the_store_discovers_through_the_engine(self) -> None:
        store = STORE.read_text(encoding="utf-8")
        self.assertIn("unifiedAssessments", store)
        self.assertIn("UnifiedInstallEngine(adapters: installMethods, facts: facts)", store)
        self.assertIn("engine.discover(package)", store)
        self.assertIn("engine.plan(package)", store)

    def test_no_package_clears_the_list_rather_than_inventing_one(self) -> None:
        store = STORE.read_text(encoding="utf-8")
        block = store[store.index("func discoverRoutes("):]
        self.assertIn("guard let package else {", block)
        self.assertIn("unifiedAssessments = []", block)


class DeviceEvidenceTests(unittest.TestCase):
    def test_only_a_device_record_is_evidence(self) -> None:
        evidence = EVIDENCE.read_text(encoding="utf-8")
        self.assertIn("return .deviceReported(bundleIdentifier: identifier, version: version)",
                      evidence)
        self.assertNotIn("return .prepared", evidence)
        self.assertNotIn("return .handedOff", evidence)

    def test_an_absent_record_reports_nothing(self) -> None:
        evidence = EVIDENCE.read_text(encoding="utf-8")
        self.assertIn("return InstallEvidence.none.report", evidence)

    def test_the_library_status_requires_a_retrieved_listing(self) -> None:
        library = LIBRARY.read_text(encoding="utf-8")
        block = library[library.index("func applyDevicePresence("):]
        self.assertIn("guard case .applied(let page) = apply else { return apply }", block)
        self.assertIn("reconcile(page: page)", block)
        # The record-array reconciliation is gone: one listing type, one path.
        self.assertNotIn("func reconcileInstalledApps(", library)

    def test_the_engine_still_has_one_installed_path(self) -> None:
        self.assertEqual(ENGINE.read_text(encoding="utf-8").count("isInstalled: true"), 1)


class NativeVerificationTests(unittest.TestCase):
    def test_ci_runs_the_package_suite_including_this_unit(self) -> None:
        ci = CI.read_text(encoding="utf-8")
        self.assertIn("swift test --package-path KagiStoreKit", ci)
        self.assertNotIn("--filter", ci)
        self.assertNotIn("--skip", ci)
        self.assertIn("UnifiedInstallEngineTests.swift", ci)

    def test_the_engine_unit_keeps_its_tests(self) -> None:
        tests = REPO_ROOT / "KagiStoreKit" / "Tests" / "Installation" / "UnifiedInstallEngineTests.swift"
        self.assertTrue(tests.exists())
        self.assertGreaterEqual(tests.read_text(encoding="utf-8").count("func test"), 15)

    def test_device_evidence_tests_exist(self) -> None:
        tests = (REPO_ROOT / "KagiStoreKit" / "Tests" / "Installation"
                 / "DeviceInstallEvidenceTests.swift")
        self.assertGreaterEqual(tests.read_text(encoding="utf-8").count("func test"), 8)


class GuardTests(unittest.TestCase):
    def test_digest_gate_is_still_fail_closed(self) -> None:
        self.assertIn("return .refused(.digestMissing)",
                      (KIT / "Downloads" / "Admission" / "DownloadIntegrityPolicy.swift")
                      .read_text(encoding="utf-8"))

    def test_signing_defaults_are_unchanged(self) -> None:
        self.assertIn("allowFallback: Bool = false",
                      (KIT / "Signing" / "Contracts" / "SigningConfiguration.swift")
                      .read_text(encoding="utf-8"))
        self.assertIn("var allowPipelineFallback = false",
                      (REPO_ROOT / "KagiStore" / "App" / "State" / "SigningStore.swift")
                      .read_text(encoding="utf-8"))

    def test_the_resolver_has_no_new_cases(self) -> None:
        source = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
                  / "AppManagementStateResolver.swift").read_text(encoding="utf-8")
        for forbidden in ("case ready", "case needsSetup", "case unsupported",
                          "case computerless"):
            self.assertNotIn(forbidden, source)


if __name__ == "__main__":
    unittest.main()
