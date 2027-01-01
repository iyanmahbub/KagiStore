from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
SHEET = (ROOT / "KagiStore/Features/Certificates/ImportCertificateSheet.swift").read_text(
    encoding="utf-8"
)
SELECTION = (
    ROOT / "KagiStore/Features/Certificates/ImportCertificateSheet+FileSelection.swift"
).read_text(encoding="utf-8")


class CertificatePairStagingAtomicityTests(unittest.TestCase):
    def test_every_input_change_invalidates_in_flight_validation_before_rechecking(self) -> None:
        self.assertEqual(SHEET.count(".onChange(of:"), 4)
        for field in ("p12URL", "provisionURL", "password", "deviceUDID"):
            block = SHEET.split(f".onChange(of: {field})", 1)[1].split("}", 1)[0]
            self.assertIn("invalidateCertificateValidation()", block)
            self.assertIn("validateImportFiles()", block)

    def test_validation_invalidation_clears_all_previous_verdicts(self) -> None:
        helper = SHEET.split("func invalidateCertificateValidation()", 1)[1].split(
            "private func validateImportFiles()", 1
        )[0]
        self.assertIn("validationGeneration.begin()", helper)
        for verdict in ("passwordValid = nil", "profileMatched = nil", "deviceIncluded = nil"):
            self.assertIn(verdict, helper)

    def test_pair_is_fully_staged_before_visible_selection_is_replaced(self) -> None:
        pair = SELECTION.split("func stageCredentialPair", 1)[1].split(
            "func detectedTarget", 1
        )[0]
        self.assertLess(pair.index("copy("), pair.index("p12URL = newIdentity"))
        self.assertLess(pair.index("profileStaged = newProfile"), pair.index("provisionURL = newProfile"))
        self.assertIn("let previousIdentity = p12URL", pair)
        self.assertIn("let previousProfile = provisionURL", pair)
        self.assertIn("committed = true", pair)

    def test_failed_pair_staging_removes_only_new_partial_files(self) -> None:
        pair = SELECTION.split("func stageCredentialPair", 1)[1].split(
            "func detectedTarget", 1
        )[0]
        self.assertIn("if !committed", pair)
        self.assertIn("removeItem(at: identityStaged)", pair)
        self.assertIn("removeItem(at: profileStaged)", pair)
        self.assertLess(pair.index("committed = true"), pair.index("if let previousIdentity"))
        self.assertLess(pair.index("committed = true"), pair.index("if let previousProfile"))

    def test_single_file_replacement_invalidates_validation_before_assignment(self) -> None:
        picked = SELECTION.split("func copyPickedFile", 1)[1].split(
            "func fileCopyErrorMessage", 1
        )[0]
        self.assertLess(picked.index("invalidateCertificateValidation()"), picked.index("p12URL = staged"))
        self.assertLess(picked.index("invalidateCertificateValidation()"), picked.index("provisionURL = staged"))

    def test_zip_pair_replacement_invalidates_previous_validation(self) -> None:
        zip_import = SELECTION.split("func importZIPBundle", 1)[1]
        self.assertIn("invalidateCertificateValidation()", zip_import)
        self.assertLess(zip_import.index("invalidateCertificateValidation()"), zip_import.index("p12URL = extractedP12"))

    def test_non_zip_selection_supersedes_in_flight_zip_extraction(self) -> None:
        helper = SELECTION.split("func supersedePendingZIPImport()", 1)[1].split(
            "func stageCredentialPair", 1
        )[0]
        self.assertIn("zipImportGeneration &+= 1", helper)
        self.assertIn("removeItem(at: pendingTempCopyURL)", helper)
        pair = SELECTION.split("func stageCredentialPair", 1)[1].split(
            "func detectedTarget", 1
        )[0]
        picked = SELECTION.split("func copyPickedFile", 1)[1].split(
            "func fileCopyErrorMessage", 1
        )[0]
        self.assertIn("supersedePendingZIPImport()", pair)
        self.assertIn("supersedePendingZIPImport()", picked)

    def test_new_zip_replaces_old_staged_archive_ownership(self) -> None:
        stage = SELECTION.split("func stageAndImportCertificateBundle", 1)[1].split(
            "func stageCredentialPair", 1
        )[0]
        self.assertLess(stage.index("supersedePendingZIPImport()"), stage.index("pendingTempCopyURL = staged"))


if __name__ == "__main__":
    unittest.main()
