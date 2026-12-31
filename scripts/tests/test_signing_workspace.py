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
        self.assertLess(
            source.index("CoreSigningPlan.prepare(for: request)"),
            source.index("let native = NativeSigner()"))
        self.assertIn("runtime, authorization, signing and verification failures", source)

    def test_plan_rejects_unsafe_input_and_output_boundaries(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningPlan.swift")
        for required in (
            "request.inputURL.isFileURL",
            "request.outputURL.isFileURL",
            "input.path != output.path",
            ".isSymbolicLinkKey",
            "manager.isWritableFile",
            "request.identity.isValid()",
            "request.identity.certificateKeyMatchVerified",
            "request.profile.isValid()",
            "request.profile.covers(bundleIdentifier:",
            "request.profile.matches(teamIdentifier:",
            "request.profileAssignments.keys.sorted()",
            "selected.covers(bundleIdentifier:",
            "selected.matches(teamIdentifier:",
            "request.entitlementOverrides.propertyListValues()",
            "profileAssignments: plannedAssignments",
        ):
            with self.subTest(required=required):
                self.assertIn(required, source)

    def test_plan_reports_deterministic_stages_and_requirements(self):
        source = read(
            "KagiStoreKit/Sources/Signing/Engines/Core/Signing/CoreSigningPlan.swift")
        for stage in (
            ".inspect", ".validateIdentity", ".reconcileProfiles",
            ".preparePackageEdits", ".prepareInjections",
            ".executeSigning", ".verifyOutput",
        ):
            with self.subTest(stage=stage):
                self.assertIn(stage, source)
        self.assertIn("SigningCompatibility.required(for: request)", source)


class SigningWorkspaceTests(unittest.TestCase):
    def test_full_workspace_exposes_all_four_engine_choices(self):
        source = read("KagiStore/Features/Library/SigningStudioPackageReviewView.swift")
        self.assertIn("SigningBackendSelection.allCases", source)
        self.assertIn("signing.workspace.engine.", source)
        self.assertIn("Allow capability fallback before signing", source)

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

    def test_quick_sheet_routes_to_full_review_without_bypassing_it(self):
        source = read("KagiStore/Features/Library/QuickSigningSheet.swift")
        self.assertIn("Quick Signing", source)
        self.assertIn("Continue to Full Signing Workspace", source)
        self.assertIn("SigningStudioPackageReviewView(context: context)", source)
        self.assertNotIn("startInstall(", source)

    def test_package_preparation_exposes_quick_and_full_entry_points(self):
        source = read("KagiStore/Features/Library/SigningPreparationSummaryView.swift")
        self.assertIn("signing.quick.open", source)
        self.assertIn("Open Full Signing Workspace", source)
        self.assertIn("QuickSigningSheet(context: context)", source)


