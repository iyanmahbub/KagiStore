"""Source-level guards for the Core signing planner and Signing Workspace."""

import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


def read(relative: str) -> str:
    return (ROOT / relative).read_text(encoding="utf-8")


class CoreSigningPlanTests(unittest.TestCase):
    def test_core_preflight_runs_before_any_signer(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigner.swift")
        plan_index = source.index("CoreSigningPlan.prepare(for: request)")
        self.assertLess(plan_index, source.index("let executor = CoreSigningExecutor()"))
        self.assertLess(plan_index, source.index("let standard = StandardSigner()"))
        self.assertNotIn("NativeSigner()", source)
        normalized = " ".join(source.lower().replace("///", " ").split())
        self.assertIn("runtime, authorization, signing and verification failures", normalized)

    def test_plan_rejects_unsafe_input_and_output_boundaries(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningPlan.swift")
        for required in (
            "request.inputURL.isFileURL",
            "request.outputURL.isFileURL",
            "input.path != output.path",
            ".isSymbolicLinkKey",
            "outputValues.isRegularFile == true",
            "Set(profileUUIDs).count == profileUUIDs.count",
            "nested bundle cannot reuse the main app profile",
            "manager.isWritableFile",
            "request.identity.isValid()",
            "request.identity.certificateKeyMatchVerified",
            "request.profile.isValid()",
            "request.profile.covers(bundleIdentifier: mainBundleIdentifier",
            "SigningEligibility.targets(appInfo: inspected, edits: request.edits)",
            "inputBundleIdentifier: inspected.bundleIdentifier",
            "request.profile.matches(teamIdentifier:",
            "request.profileAssignments.keys.sorted()",
            "selected.covers(bundleIdentifier:",
            "selected.matches(teamIdentifier:",
            "request.entitlementOverrides.propertyListValues()",
            "profileAssignments: plannedAssignments",
            "validateProfileAssignmentCoverage(",
            "assignments.count == signingTargets.count",
            "Set(grouped.keys) == targetSet",
            "Profile assignments must match the edited signing targets exactly, without duplicates or omissions.",
            "guard let main = grouped[mainBundleIdentifier]?.first",
        ):
            with self.subTest(required=required):
                self.assertIn(required, source)

    def test_core_owns_its_signing_executor(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigner.swift")
        executor = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningExecutor.swift")
        self.assertIn("CoreSigningExecutor()", source)
        self.assertIn("executor.sign(request, plan: plan)", source)
        self.assertIn("CoreSigningExecutionJournal(plan: plan)", executor)
        self.assertIn("journal.complete(.executeSigning", executor)
        self.assertIn("journal.complete(.verifyOutput", executor)
        self.assertIn("staged output recovery artifact", executor)
        self.assertNotIn("native.sign(request)", source)
        for operation in (
            "PackageEditor().apply",
            "PackageInjector(options:",
            "BundleSigningSupport.signImages",
            "StructuralVerifier.verify",
            "SignatureVerifier.verify",
            "SigningOutput.stageAndCommit",
        ):
            with self.subTest(operation=operation):
                self.assertIn(operation, executor)

    def test_core_execution_rechecks_the_preflight_package(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningExecutor.swift")
        self.assertIn("plan.inputByteCount", source)
        self.assertIn("plan.inputSHA256", source)
        self.assertIn("The input package contents changed after Core completed its preflight plan.", source)
        self.assertIn("The input package changed while Core was staging its archive.", source)
        self.assertIn("digestAfterExtraction == plan.inputSHA256", source)
        self.assertIn("appInfo.bundleIdentifier == plan.inputBundleIdentifier", source)
        self.assertIn("plannedProfileAssignments", source)
        self.assertIn("KagiStore-core-", source)

    def test_core_surfaces_workspace_cleanup_failure_and_recovery_path(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningExecutor.swift")
        self.assertIn("workspace cleanup also failed", source)
        self.assertIn("Recoverable workspace remains at", source)
        self.assertIn("journal.failCurrent(with: operationError)", source)
        self.assertIn("journal.summary", source)
        self.assertIn("FileManager.default.removeItem(at: workspace)", source)

    def test_core_journal_tracks_stage_and_artifact_lifecycle(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningExecutionJournal.swift")
        for required in (
            "case planned",
            "case running",
            "case completed",
            "case failed",
            "case cancelled",
            "case committed",
            "case preserved",
            "case cleanupFailed",
            "mutating func failCurrent(with error: any Error)",
            "var summary: String",
        ):
            with self.subTest(required=required):
                self.assertIn(required, source)
        tests = read(
            "KagiStoreKit/Tests/Signing/CoreSigningExecutionJournalTests.swift")
        self.assertIn("testFailureAndCancellationAreRecordedAgainstActiveStage", tests)
        self.assertIn("testArtifactLifecycleCanRecordCommitPreservationAndRecovery", tests)

    def test_plan_reports_deterministic_stages_and_requirements(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningPlan.swift")
        for stage in (
            ".inspect", ".validateIdentity", ".reconcileProfiles", ".stageArchive",
            ".preparePackageEdits", ".prepareInjections",
            ".executeSigning", ".verifyOutput",
        ):
            with self.subTest(stage=stage):
                self.assertIn(stage, source)
        self.assertIn("SigningCompatibility.required(for: request)", source)


class CoreExecutionOrderingTests(unittest.TestCase):
    def test_nested_code_is_signed_deepest_first_before_parent_seals(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Preparation/BundleSigningSupport.swift")
        self.assertIn("for bundle in bundles.sorted(by:", source)
        self.assertIn("$0.depth > $1.depth", source)
        self.assertIn("let sealHash = try sealBundle(bundle) {", source)
        self.assertIn("try signImage(at: executable, context: context, request: request)", source)
        self.assertLess(
            source.index("for image in loose.sorted"),
            source.index("let sealHash = try sealBundle(bundle)"))
        self.assertLess(
            source.index("let sealHash = try sealBundle(bundle)"),
            source.index("try signImage(at: executable, context: context, request: request)"))

    def test_output_transaction_verifies_before_atomic_commit_and_preserves_existing_file(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Verification/SigningOutput.swift")
        self.assertLess(
            source.index("try await produceAndVerify(staged)"),
            source.index("try commit(staged, to: destination)"))
        self.assertIn("_ = try manager.replaceItemAt(destination, withItemAt: staged)", source)
        self.assertIn("TransactionError.stagingCleanupFailed", source)
        self.assertIn("try FileManager.default.removeItem(at: staged)", source)


class SigningWorkspaceTests(unittest.TestCase):
    def test_auto_preserves_concrete_core_executor_identity(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Auto/Signing/AutoSigner.swift")
        self.assertIn("execution.result.executedBackendID", source)
        self.assertIn("execution.result.executedBackendName", source)
        self.assertIn("executedBackendID: executedBackendID", source)

    def test_full_workspace_exposes_all_four_engine_choices(self):
        source = read("KagiStore/Features/Library/SigningStudioPackageReviewView.swift")
        self.assertIn("SigningBackendSelection.allCases", source)
        self.assertIn("signing.workspace.engine.", source)
        self.assertIn("Allow capability fallback before signing", source)
        self.assertIn("Automatic (recommended)", source)
        self.assertIn("AutoSigningPlan.plan(", source)
        self.assertIn("Auto → \\(plan.backend.displayName)", source)

    def test_full_workspace_retains_profile_and_delivery_review(self):
        source = read("KagiStore/Features/Library/SigningStudioPackageReviewView.swift")
        for feature in (
            "Per-bundle provisioning profiles",
            "Delivery and package edits",
            "Review package edits and injections",
            "Queue reviewed package for signing",
        ):
            with self.subTest(feature=feature):
                self.assertIn(feature, source)
        self.assertIn("guard !isQueueing, !hasQueued, packageMatchesInspection", source)
        self.assertIn(".disabled(isQueueing || hasQueued)", source)
        self.assertIn("let selectedChannel = resolvedChannel", source)
        self.assertIn('idempotencyKey: "library-preparation:', source)

    def test_quick_sheet_uses_strict_queue_and_full_review_fallback(self):
        source = read("KagiStore/Features/Library/QuickSigningSheet.swift")
        self.assertIn("Quick Signing", source)
        self.assertIn("Advanced Settings · Full Signing Workspace", source)
        self.assertIn("SigningStudioPackageReviewView(context: context)", source)
        self.assertIn("SigningStudioRequestBuilder.makeRequest(", source)
        self.assertIn("SigningPreparationDiagnostics.matchesInspectedBytes(", source)
        self.assertIn("await downloadStore.startInstall(", source)
        self.assertIn("signing.quick.start", source)
        self.assertIn("automaticProfileAssignments", source)
        self.assertIn("Automatic (recommended)", source)
        self.assertIn("selectedIdentity", source)
        self.assertIn("private var engineSummary: String", source)
        self.assertIn("AutoSigningPlan.plan(", source)
        self.assertIn("Text(engineSummary)", source)
        self.assertIn("let selectedEngine = engineSelection", source)
        self.assertIn("let selectedChannel = resolvedChannel", source)
        self.assertIn("settingsStore.setSigningMode(selectedEngine)", source)
        self.assertIn(".disabled(isQueueing || isVerifyingPackage)", source)

    def test_package_preparation_exposes_quick_and_full_entry_points(self):
        source = read("KagiStore/Features/Library/SigningPreparationSummaryView.swift")
        self.assertIn("signing.quick.open", source)
        self.assertIn("Open Full Signing Workspace", source)
        self.assertIn("QuickSigningSheet(context: context)", source)


