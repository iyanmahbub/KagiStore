from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
INCOMING = (ROOT / "KagiStore/App/Environment/AppEnvironment+IncomingCredentials.swift").read_text(
    encoding="utf-8"
)
FILE_IMPORTS = (ROOT / "KagiStore/App/Environment/AppEnvironment+FileImports.swift").read_text(
    encoding="utf-8"
)


class IncomingCertificateHandoffLifecycleTests(unittest.TestCase):
    def test_replacement_updates_pending_handoff_as_one_operation(self) -> None:
        helper = INCOMING.split("func replacePendingCertificateHandoff(", 1)[1].split(
            "/// Saves a provisioning profile", 1
        )[0]
        self.assertIn("pendingP12URL = p12URL", helper)
        self.assertIn("pendingProvisionData = profileData", helper)
        self.assertIn("pendingP12Password = password", helper)
        self.assertIn("pendingRoute = .certificates", helper)

    def test_replacement_only_removes_files_from_managed_import_roots(self) -> None:
        helper = INCOMING.split("func replacePendingCertificateHandoff(", 1)[1].split(
            "/// Saves a provisioning profile", 1
        )[0]
        self.assertIn("incomingCredentialsDirectory", helper)
        self.assertIn('appendingPathComponent("Imports"', helper)
        self.assertIn("candidate.deletingLastPathComponent() == $0", helper)
        self.assertIn("FileManager.default.removeItem(at: candidate)", helper)

    def test_successful_password_import_removes_staged_p12(self) -> None:
        method = INCOMING.split("func saveIncomingCertificate(", 1)[1]
        self.assertIn("if imported, signingStore.lastError == nil", method)
        self.assertIn("try? FileManager.default.removeItem(at: destination)", method)

    def test_failed_password_import_retains_reviewable_handoff(self) -> None:
        method = INCOMING.split("func saveIncomingCertificate(", 1)[1]
        self.assertIn("replacePendingCertificateHandoff(", method)
        self.assertIn("automatic import did not complete", method)

    def test_zip_handoff_publishes_after_staging_and_cleans_failed_stage(self) -> None:
        method = FILE_IMPORTS.split("private func importCertificateBundle(", 1)[1].split(
            "/// Streams a ZIP", 1
        )[0]
        self.assertLess(
            method.index("try identityData.write(to: stored"),
            method.index("replacePendingCertificateHandoff("),
        )
        self.assertIn("if let stagedIdentity", method)
        self.assertIn("FileManager.default.removeItem(at: stagedIdentity)", method)
        self.assertIn("stagedIdentity = nil", method)

    def test_zip_handoff_no_longer_assigns_pending_fields_individually(self) -> None:
        method = FILE_IMPORTS.split("private func importCertificateBundle(", 1)[1].split(
            "/// Streams a ZIP", 1
        )[0]
        self.assertNotIn("pendingP12URL = stored", method)
        self.assertNotIn("pendingProvisionData = profileData", method)
        self.assertNotIn("pendingP12Password = password", method)


if __name__ == "__main__":
    unittest.main()
