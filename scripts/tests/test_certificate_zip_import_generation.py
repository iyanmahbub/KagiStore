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


class CertificateZIPImportGenerationTests(unittest.TestCase):
    def test_zip_import_has_a_monotonic_request_generation(self) -> None:
        self.assertIn("@State var zipImportGeneration: UInt64 = 0", SHEET)
        self.assertIn("zipImportGeneration &+= 1", SELECTION)
        self.assertIn("let generation = zipImportGeneration", SELECTION)

    def test_stale_extraction_is_cleaned_without_replacing_current_selection(self) -> None:
        stale_guard = SELECTION.index("guard zipImportGeneration == generation else")
        cleanup = SELECTION.index("removeItem(at: extractionRoot)", stale_guard)
        p12_assignment = SELECTION.index("p12URL = extractedP12", stale_guard)
        self.assertLess(stale_guard, cleanup)
        self.assertLess(cleanup, p12_assignment)
        self.assertIn("provisionURL = extractedProfile", SELECTION)

    def test_stale_failures_do_not_overwrite_current_error_state(self) -> None:
        catch_block = SELECTION.index("} catch {", SELECTION.index("func importZIPBundle"))
        stale_error_guard = SELECTION.index("guard zipImportGeneration == generation else { return }", catch_block)
        error_assignment = SELECTION.index("errorMessage = error.localizedDescription", stale_error_guard)
        self.assertLess(stale_error_guard, error_assignment)

    def test_completed_staging_archive_is_removed_without_clearing_a_newer_one(self) -> None:
        archive_guard = SELECTION.index("pendingTempCopyURL.standardizedFileURL == archiveURL.standardizedFileURL")
        clear_state = SELECTION.index("self.pendingTempCopyURL = nil", archive_guard)
        self.assertLess(archive_guard, clear_state)


if __name__ == "__main__":
    unittest.main()
