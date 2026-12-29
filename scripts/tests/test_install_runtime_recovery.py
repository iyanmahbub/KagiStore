"""Contract tests for runtime obstacle mapping, the operation lifecycle and recovery.

Swift is read as text; these pin the claims the installation screen is allowed
to make, the states an operation may pass through, how a failure becomes a known
obstacle (or is honestly left unknown), and that only a device report is treated
as an installation.
"""

from __future__ import annotations

import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
KIT = REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation"
ENGINE = KIT / "InstallationService" / "UnifiedInstallEngine.swift"
LIFECYCLE = KIT / "InstallationService" / "InstallOperationLifecycle.swift"
MAPPING = KIT / "Diagnostics" / "RuntimeObstacleMapping.swift"
RECOVERY = KIT / "InstallationService" / "InstallRecovery.swift"
QUEUE = KIT / "InstallationService" / "InstallQueue.swift"
CHECKPOINT = REPO_ROOT / "KagiStoreKit" / "Sources" / "Jobs" / "Persistence" / "JobCheckpointStore.swift"
RECOVERY_JOB = REPO_ROOT / "KagiStoreKit" / "Sources" / "Jobs" / "Recovery" / "JobRecoveryCoordinator.swift"
DOWNLOAD_STORE = REPO_ROOT / "KagiStore" / "App" / "State" / "DownloadStore.swift"
OPERATION_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "InstallOperationSection.swift"
INSTALL_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Installation" / "InstallationView.swift"
DOWNLOADS_VIEW = REPO_ROOT / "KagiStore" / "Features" / "Library" / "DownloadsView.swift"
RESOLVER = (REPO_ROOT / "KagiStore" / "Features" / "AppManagement"
            / "AppManagementStateResolver.swift")


class ObstacleVocabularyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.engine = ENGINE.read_text(encoding="utf-8")

    def test_every_runtime_failure_has_a_named_obstacle(self) -> None:
        for case in (
            "missingPairingRecord", "expiredPairingRecord", "transportUnavailable",
            "authenticationRequired", "authenticationFailed", "twoFactorRejected",
            "missingSigningIdentity", "missingProfile", "invalidSignature",
            "unsupportedCapability", "deviceDisconnected", "installationRejected",
            "verificationFailed", "cancelled", "timedOut",
        ):
            self.assertIn(f"case {case}", self.engine, case)

    def test_every_obstacle_names_its_stage_title_and_steps(self) -> None:
        start = self.engine.index("public enum InstallObstacle")
        end = self.engine.index("/// The evidence an installation claim")
        block = self.engine[start:end]
        cases = (
            "missingPairingRecord", "expiredPairingRecord", "transportUnavailable",
            "authenticationRequired", "authenticationFailed", "twoFactorRejected",
            "missingSigningIdentity", "missingProfile", "invalidSignature",
            "unsupportedCapability", "deviceDisconnected", "installationRejected",
            "verificationFailed", "cancelled", "timedOut",
        )
        for case in cases:
            self.assertGreaterEqual(
                block.count(f"case .{case}"), 3, f"{case} is missing a switch arm")
        self.assertIn("public var identifier: String", block)
        self.assertIn("public var title: String", block)
        self.assertIn("public var nextSteps: [String]", block)

    def test_obstacles_are_still_filtered_by_plan_stage(self) -> None:
        self.assertIn("public static func obstacles(for stages:", self.engine)

    def test_mapping_never_invents_a_cause(self) -> None:
        mapping = MAPPING.read_text(encoding="utf-8")
        self.assertIn("public let obstacle: InstallObstacle?", mapping)
        self.assertIn("return nil", mapping)
        self.assertIn("unmapped", mapping)
        self.assertIn("Nothing was installed", mapping)
        recovery = RECOVERY.read_text(encoding="utf-8")
        self.assertIn("was not recognised exactly", recovery)

    def test_mapping_is_reused_by_the_queue(self) -> None:
        queue = QUEUE.read_text(encoding="utf-8")
        self.assertIn("InstallObstacleMapper.map(error, at: stage)", queue)
        self.assertIn("InstallRecoveryPlan.plan(", queue)
        self.assertIn("runtimeObstacle", queue)

    def test_mapping_keeps_redaction(self) -> None:
        mapping = MAPPING.read_text(encoding="utf-8")
        self.assertIn("public static func redacted", mapping)
        for token in ("<account>", "<redacted>", "<digest>", "<payload>"):
            self.assertIn(token, mapping)

    def test_typed_target_failures_are_not_parsed_from_text(self) -> None:
        mapping = MAPPING.read_text(encoding="utf-8")
        self.assertIn("public static func map(targetError error: InstallTargetError)", mapping)
        self.assertIn("case .pairingRequired:", mapping)
        self.assertIn("case .unsupportedPairingIdentity:", mapping)


class LifecycleTests(unittest.TestCase):
    def setUp(self) -> None:
        self.lifecycle = LIFECYCLE.read_text(encoding="utf-8")

    def test_all_required_states_exist(self) -> None:
        for case in (
            "queued", "preparing", "authenticating", "signing", "verifyingPackage",
            "prepared", "handingOff", "handedOff", "awaitingDeviceEvidence",
            "deviceReported", "failed", "cancelled",
        ):
            self.assertIn(f"case {case}", self.lifecycle, case)

    def test_transitions_are_exhaustive_and_one_way(self) -> None:
        self.assertIn("public func canTransition(to next: InstallOperationState) -> Bool",
                      self.lifecycle)
        self.assertIn("guard self != next else { return false }", self.lifecycle)
        self.assertIn("(.failed, .queued)", self.lifecycle)
        self.assertIn("(.cancelled, .queued)", self.lifecycle)

    def test_only_a_device_report_is_installed(self) -> None:
        self.assertIn("public var isDeviceReported: Bool { self == .deviceReported }",
                      self.lifecycle)
        self.assertIn("guard case .deviceReported = newEvidence else", self.lifecycle)
        self.assertIn("Device evidence is applied through `recordDeviceReport` only.",
                      self.lifecycle)

    def test_a_device_report_needs_the_operations_own_bundle(self) -> None:
        self.assertIn("guard let expected = self.bundleIdentifier,", self.lifecycle)
        self.assertIn("expected == bundleIdentifier", self.lifecycle)
        self.assertIn("state.canTransition(to: .deviceReported)", self.lifecycle)

    def test_history_is_bounded(self) -> None:
        self.assertIn("public static let historyLimit", self.lifecycle)
        self.assertIn("history.removeFirst", self.lifecycle)

    def test_the_operation_carries_no_credentials(self) -> None:
        for forbidden in ("password", "privateKey", "pairingPayload", "rawToken"):
            self.assertNotIn(forbidden, self.lifecycle)


class QueueIntegrationTests(unittest.TestCase):
    def setUp(self) -> None:
        self.queue = QUEUE.read_text(encoding="utf-8")

    def test_success_records_evidence_not_installation(self) -> None:
        self.assertIn("private func recordDelivery(", self.queue)
        self.assertIn("evidence = .prepared(url)", self.queue)
        self.assertIn("evidence = .handedOff(.otaLink)", self.queue)
        self.assertIn("to: .awaitingDeviceEvidence", self.queue)
        succeeded = self.queue[self.queue.index("case .succeeded"):]
        self.assertNotIn(".deviceReported", succeeded[:400])

    def test_only_a_listing_settles_an_operation(self) -> None:
        self.assertIn("public func applyDeviceListing(", self.queue)
        # The listing has to pass the operation's own gate before it can settle it;
        # the evidence walk itself lives in the lifecycle type, not in a second path.
        self.assertIn("operation.deviceReport(in: page)", self.queue)
        self.assertIn("operation.recordDeviceReport(", self.queue)
        # Only the listing path writes device evidence into an operation.
        self.assertEqual(self.queue.count("recordDeviceReport("), 1)

    def test_a_package_and_device_are_installed_once(self) -> None:
        self.assertIn("activeOperationKeys", self.queue)
        self.assertIn("InstallOperationKey.key(for: request)", self.queue)
        self.assertIn("return existing.id", self.queue)

    def test_retries_are_bounded_by_the_queue_policy(self) -> None:
        self.assertIn("private let retryPolicy: RetryPolicy", self.queue)
        self.assertIn("policy: retryPolicy", self.queue)
        recovery = RECOVERY.read_text(encoding="utf-8")
        self.assertIn("policy.shouldRetry(attempt: attempts)", recovery)
        self.assertIn("No attempts left after", recovery)

    def test_cancellation_is_recorded_as_cancellation(self) -> None:
        self.assertIn("private func cancelOperation(", self.queue)
        self.assertIn("operation.cancel()", self.queue)

    def test_recovery_is_written_to_the_journal(self) -> None:
        checkpoint = CHECKPOINT.read_text(encoding="utf-8")
        for field in ("bundleIdentifier", "deviceUDID", "route", "stage", "startedAt",
                      "updatedAt", "obstacle", "recoveryAction", "recoveryAttempts",
                      "deviceReportedVersion", "outcome"):
            self.assertIn(field, checkpoint, field)
        import re
        snapshot = checkpoint[
            checkpoint.index("public struct OperationSnapshot"):
            checkpoint.index("public init(\n                bundleIdentifier:")]
        fields = set(re.findall(r"public let (\w+):", snapshot))
        self.assertEqual(
            fields,
            {
                "bundleIdentifier", "deviceUDID", "route", "stage", "startedAt",
                "updatedAt", "obstacle", "recoveryAction", "recoveryAttempts",
                "deviceReportedVersion", "outcome",
            },
        )

    def test_interrupted_operations_are_not_replayed(self) -> None:
        coordinator = RECOVERY_JOB.read_text(encoding="utf-8")
        self.assertIn("public let operation: JobCheckpointStore.Checkpoint.OperationSnapshot?",
                      coordinator)
        self.assertIn("requiresPrerequisiteCheck", coordinator)
        self.assertIn("was not replayed", coordinator)
        self.assertIn("safeResumeStep: nil", coordinator)


class UIConsistencyTests(unittest.TestCase):
    def setUp(self) -> None:
        self.view = OPERATION_VIEW.read_text(encoding="utf-8")
        self.install_view = INSTALL_VIEW.read_text(encoding="utf-8")

    def test_the_section_is_part_of_the_installation_screen(self) -> None:
        self.assertIn("InstallOperationSection()", self.install_view)
        self.assertIn("InstallRoutePlanSection()", self.install_view)

    def test_the_row_shows_the_queue_state_not_a_copy(self) -> None:
        self.assertIn("@EnvironmentObject private var downloadStore: DownloadStore", self.view)
        self.assertIn("item.installOperation", self.view)
        self.assertIn("operation.state.title", self.view)
        self.assertIn("operation.report.detail", self.view)

    def test_the_row_shows_route_failure_and_next_action(self) -> None:
        self.assertIn('LabeledContent("Route"', self.view)
        self.assertIn("obstacle.title", self.view)
        self.assertIn("recovery.action.title", self.view)
        self.assertIn("recovery.steps", self.view)
        self.assertIn("recovery.retryEligible", self.view)
        self.assertIn("DisclosureGroup(\"History\")", self.view)

    def test_the_row_uses_existing_tokens(self) -> None:
        self.assertIn("Theme.success", self.view)
        self.assertIn("Theme.warning", self.view)
        self.assertIn("Theme.danger", self.view)
        self.assertIn("Theme.shortDate", self.view)

    def test_the_footnote_denies_handoff_as_installation(self) -> None:
        self.assertIn("is progress, not", self.view)
        self.assertIn("Only a report from the device itself", self.view)

    def test_download_rows_show_stage_and_evidence(self) -> None:
        downloads = DOWNLOADS_VIEW.read_text(encoding="utf-8")
        self.assertIn('LabeledContent("Stage"', downloads)
        self.assertIn('LabeledContent("Evidence"', downloads)
        self.assertIn("operation.obstacle", downloads)

    def test_the_store_carries_the_queue_operation(self) -> None:
        store = DOWNLOAD_STORE.read_text(encoding="utf-8")
        self.assertIn("var installOperation: InstallOperation?", store)
        self.assertIn("items[index].installOperation = job.operation", store)
        self.assertIn("func applyDeviceListing(\n        _ listing: DeviceAppListing", store)

    def test_no_sixth_tab_and_no_new_resolver_cases(self) -> None:
        root = (REPO_ROOT / "KagiStore" / "App" / "Navigation" / "RootTabView.swift")
        text = root.read_text(encoding="utf-8")
        self.assertIn("enum RootTab: String, CaseIterable, Hashable", text)
        tab_block = text[text.index("enum RootTab"):text.index("var title: String")]
        self.assertEqual(tab_block.count("    case "), 5)
        resolver = RESOLVER.read_text(encoding="utf-8")
        for forbidden in ("deviceReported", "awaitingDeviceEvidence", "handingOff"):
            self.assertNotIn(forbidden, resolver)


class GuardTests(unittest.TestCase):
    def test_the_only_installed_claim_is_the_evidence_report(self) -> None:
        kit = "\n".join(
            path.read_text(encoding="utf-8")
            for path in KIT.rglob("*.swift"))
        self.assertEqual(kit.count("isInstalled: true"), 1)

    def test_digest_and_signing_gates_are_unchanged(self) -> None:
        policy = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Downloads" / "Admission"
                  / "DownloadIntegrityPolicy.swift").read_text(encoding="utf-8")
        self.assertIn("return .refused(.digestMissing)", policy)
        signing = (REPO_ROOT / "KagiStoreKit" / "Sources" / "Signing" / "Contracts"
                   / "SigningConfiguration.swift").read_text(encoding="utf-8")
        self.assertIn("allowFallback: Bool = false", signing)

    def test_the_package_suite_still_runs_unfiltered_in_ci(self) -> None:
        ci = (REPO_ROOT / ".github" / "workflows" / "ci.yml").read_text(encoding="utf-8")
        self.assertIn("swift test --package-path KagiStoreKit", ci)
        self.assertNotIn("--filter", ci)
        self.assertNotIn("--skip", ci)

    def test_the_new_unit_tests_exist(self) -> None:
        tests = REPO_ROOT / "KagiStoreKit" / "Tests" / "Installation"
        for name, minimum in (
            ("RuntimeObstacleMappingTests.swift", 20),
            ("InstallOperationLifecycleTests.swift", 15),
            ("InstallRecoveryTests.swift", 14),
            ("DeviceInstallEvidenceTests.swift", 8),
            ("UnifiedInstallEngineTests.swift", 15),
        ):
            source = (tests / name).read_text(encoding="utf-8")
            self.assertGreaterEqual(source.count("func test"), minimum, name)

    def test_the_new_sources_name_no_tool_or_project(self) -> None:
        """The lifecycle, mapping and recovery copy describe workflows only.

        A source-attribution rule, not a vocabulary list: the files this unit
        added must not reference an assistant, a model or a reference project.
        """
        tokens = ("assistant", "model-generated", "reference project",
                  "ported from", "vendored")
        for path in (MAPPING, LIFECYCLE, RECOVERY, QUEUE, CHECKPOINT,
                     RECOVERY_JOB, OPERATION_VIEW,
                     REPO_ROOT / "KagiStoreKit" / "Tests" / "Installation"
                     / "InstallRecoveryTests.swift"):
            text = path.read_text(encoding="utf-8").lower()
            for token in tokens:
                self.assertNotIn(token, text, f"{path.name}: {token}")


if __name__ == "__main__":
    unittest.main()
