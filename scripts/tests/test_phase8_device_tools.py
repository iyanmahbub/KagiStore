"""Source-contract checks for Phase 8 device and developer tooling."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]


class Phase8DeviceToolsTests(unittest.TestCase):
    def read(self, path: str) -> str:
        return (ROOT / path).read_text(encoding="utf-8")

    def test_support_report_is_bounded_and_redacted(self) -> None:
        source = self.read(
            "KagiStoreKit/Sources/Devices/Diagnostics/DeveloperSupportReport.swift"
        )
        self.assertIn("maximumDiagnosticLines = 200", source)
        self.assertIn("maximumDiagnosticLineCharacters = 2_048", source)
        self.assertIn("maximumEncodedBytes = 1_048_576", source)
        self.assertIn("redactor.redact(bounded)", source)
        self.assertIn("schemaVersion: Int", source)
        self.assertNotRegex(
            source,
            r"public let (?:udid|serialNumber|pairingRecord|privateKey|password)\b",
        )

    def test_diagnostics_ui_exports_report_from_existing_logger(self) -> None:
        source = self.read("KagiStore/Features/Tools/DeviceDiagnosticsView.swift")
        self.assertIn("AppDiagnosticLogger.shared.snapshot()", source)
        self.assertIn("DeveloperSupportReport(", source)
        self.assertIn("ShareLink(item: supportReportURL)", source)
        self.assertIn("Review the file before sharing.", source)

    def test_jit_ui_does_not_claim_unavailable_attach_is_enabled(self) -> None:
        source = self.read("KagiStore/Features/Tools/JITView.swift")
        self.assertIn("debugger-attach transport is not available", source)
        self.assertIn('Label("Unavailable", systemImage: "lock")', source)
        self.assertNotIn("enableJIT(for: entry)", source)
        self.assertNotIn('Button("Enable")', source)

    def test_jit_script_runner_bounds_and_validates_script_output(self) -> None:
        source = self.read(
            "KagiStoreKit/Sources/JIT/Sessions/JITScriptRunner.swift"
        )
        self.assertIn("maximumSourceBytes = 64 * 1_024", source)
        self.assertIn("maximumLogLines = 200", source)
        self.assertIn("maximumLaunchArguments = 64", source)
        self.assertIn("maximumEnvironmentEntries = 32", source)
        self.assertIn("didRequestLaunch", source)
        self.assertIn("invalidLaunchRequest", source)
        self.assertIn("outputLimitExceeded", source)

    def test_jit_retryable_failures_can_restart_but_terminal_failures_cannot(self) -> None:
        source = self.read(
            "KagiStoreKit/Sources/JIT/Sessions/JITSessionEngine.swift"
        )
        self.assertIn("case .failed:", source)
        self.assertIn("mayStart = canRetryWithAnotherMode", source)
        tests = self.read("KagiStoreKit/Tests/JIT/JITBatch2Tests.swift")
        self.assertIn("testRetryableAttachFailureCanStartAnotherMode", tests)
        self.assertIn("testNonRetryableFailureCannotRestartSession", tests)

    def test_jit_runner_regression_tests_cover_limits(self) -> None:
        source = self.read("KagiStoreKit/Tests/JIT/JITScriptRunnerSafetyTests.swift")
        self.assertIn("testOversizedSourceIsRejectedBeforeRuntimeCreation", source)
        self.assertIn("testDuplicateLaunchRequestsAreRejected", source)
        self.assertIn("testLogOutputIsBounded", source)

    def test_phase_evidence_states_external_validation_boundary(self) -> None:
        source = self.read("docs/installation/phase-8-reference-evidence.md")
        self.assertIn("privacy-safe developer support report", source.lower())
        self.assertIn("have not been run", source)

    def test_developer_tools_exposes_self_test_and_truthful_jit_status(self) -> None:
        source = self.read("KagiStore/Features/Tools/ToolsView.swift")
        self.assertIn('title: "Self-Test"', source)
        self.assertIn('destination: .selfTest', source)
        self.assertIn('case .selfTest: AnyView(SelfTestRunnerView())', source)
        self.assertIn('subtitle: "Review JIT readiness and diagnostics"', source)
        self.assertNotIn('subtitle: "Enable JIT for a paired app"', source)
        jit = self.read("KagiStore/Features/Tools/JITView.swift")
        self.assertIn("Run only trusted scripts.", jit)
        self.assertIn("cannot forcibly interrupt a script", jit)


    def test_self_test_covers_device_capability_and_live_container_boundaries(self) -> None:
        source = self.read("KagiStore/Features/Settings/Diagnostics/SelfTestSuite.swift")
        self.assertIn("deviceCapabilityGates", source)
        self.assertIn("deviceRegistryEvidence", source)
        self.assertIn("liveContainerHandoff", source)
        self.assertIn("unconfigured == .transportNotConfigured", source)
        self.assertIn('active.capabilities.isUnobserved', source)
        self.assertIn('url.scheme == "livecontainer2"', source)
        self.assertIn("insecure.url == nil", source)


if __name__ == "__main__":
    unittest.main()
