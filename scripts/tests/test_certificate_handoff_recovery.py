from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
INCOMING = (ROOT / "KagiStore/App/Environment/AppEnvironment+IncomingCredentials.swift").read_text(encoding="utf-8")
ENVIRONMENT = (ROOT / "KagiStore/App/Environment/AppEnvironment.swift").read_text(encoding="utf-8")
CERTIFICATES = (ROOT / "KagiStore/Features/Certificates/CertificatesView.swift").read_text(encoding="utf-8")
FILE_IMPORTS = (ROOT / "KagiStore/App/Environment/AppEnvironment+FileImports.swift").read_text(encoding="utf-8")


class CertificateHandoffRecoveryTests(unittest.TestCase):
    def test_manifest_persists_only_identity_and_profile_filenames(self) -> None:
        manifest = INCOMING.split("private struct PendingCertificateHandoff", 1)[1].split("}", 1)[0]
        self.assertIn("identityFilename: String", manifest)
        self.assertIn("profileFilename: String?", manifest)
        self.assertNotIn("password", manifest.lower())

    def test_recovery_rejects_unmanaged_or_unsafe_files(self) -> None:
        recovery = INCOMING.split("func recoverPendingCertificateHandoff()", 1)[1].split(
            "/// Completes or cancels", 1
        )[0]
        self.assertIn("isSafeManagedCredential", recovery)
        self.assertIn("maximumIncomingCredentialFileSize", recovery)
        self.assertIn("pendingP12Password = nil", recovery)
        self.assertIn("pendingRoute = .certificates", recovery)

    def test_clear_removes_manifest_owned_files_and_transient_secrets(self) -> None:
        clear = INCOMING.split("func clearPendingCertificateHandoff()", 1)[1].split(
            "private func removeManagedIncomingCredential", 1
        )[0]
        self.assertIn("manifest?.identityFilename", clear)
        self.assertIn("manifest?.profileFilename", clear)
        self.assertIn("pendingProvisionData = nil", clear)
        self.assertIn("pendingP12Password = nil", clear)

    def test_bootstrap_recovers_handoff_after_store_load(self) -> None:
        self.assertLess(
            ENVIRONMENT.index("await signingStore.load()"),
            ENVIRONMENT.index("recoverPendingCertificateHandoff()"),
        )

    def test_cancel_cleans_handoff_but_submit_failure_preserves_retry(self) -> None:
        binding = CERTIFICATES.split("get: { pendingP12 != nil }", 1)[1].split("PasswordPromptSheet", 1)[0]
        self.assertIn("if !isSubmittingPendingP12", binding)
        self.assertIn("environment.clearPendingCertificateHandoff()", binding)
        self.assertIn("let onSubmit: (String) -> Bool", CERTIFICATES)
        self.assertIn("guard imported else", CERTIFICATES)
        self.assertIn("return false", CERTIFICATES)

    def test_zip_identity_is_staged_in_recoverable_directory(self) -> None:
        method = FILE_IMPORTS.split("func importCertificateBundle(", 1)[1].split(
            "/// Streams a ZIP", 1
        )[0]
        self.assertIn('appendingPathComponent("IncomingCertificates"', method)
        self.assertLess(method.index("try identityData.write(to: stored"), method.index("replacePendingCertificateHandoff("))


    def test_stale_cleanup_runs_after_recovery(self) -> None:
        self.assertLess(
            ENVIRONMENT.index("recoverPendingCertificateHandoff()"),
            ENVIRONMENT.index("cleanupStaleIncomingCertificateArtifacts()"),
        )

    def test_stale_cleanup_is_age_and_namespace_scoped(self) -> None:
        cleanup = INCOMING.split("func cleanupStaleIncomingCertificateArtifacts(", 1)[1].split(
            "/// Saves a provisioning profile", 1
        )[0]
        self.assertIn("7 * 24 * 60 * 60", cleanup)
        self.assertIn('filename.hasPrefix("Certificate-")', cleanup)
        self.assertIn('filename.hasPrefix("PendingProfile-")', cleanup)
        self.assertIn("modified < cutoff", cleanup)
        self.assertIn("!retained.contains(filename)", cleanup)
        self.assertIn("values.isSymbolicLink != true", cleanup)

    def test_pending_profile_namespace_does_not_overlap_saved_profiles(self) -> None:
        self.assertIn('"PendingProfile-\\(UUID().uuidString).mobileprovision"', INCOMING)
        self.assertIn('"Profile-\\(UUID().uuidString).mobileprovision"', INCOMING)


if __name__ == "__main__":
    unittest.main()
