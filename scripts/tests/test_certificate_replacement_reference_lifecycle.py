from __future__ import annotations

import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
CERTIFICATES = (ROOT / "KagiStore/Features/Certificates/CertificatesView.swift").read_text(encoding="utf-8")
SETTINGS = (ROOT / "KagiStore/App/State/SettingsStore.swift").read_text(encoding="utf-8")
SIGNING = (ROOT / "KagiStore/App/State/SigningStore.swift").read_text(encoding="utf-8")


class CertificateReplacementReferenceLifecycleTests(unittest.TestCase):
    def test_new_certificate_does_not_inherit_another_fingerprint_preference(self) -> None:
        imported = SIGNING.split("func importP12(data:", 1)[1].split(
            "/// Removes one certificate", 1
        )[0]
        self.assertIn("certificateFingerprint(for: $0) == fingerprint", imported)
        self.assertIn("matchingEntry?.profileBase64", imported)
        self.assertNotIn("signingIdentityReferencesByBundleIdentifier", imported)

    def test_unresolved_per_app_preferences_are_visible(self) -> None:
        section = CERTIFICATES.split(
            "private var unresolvedSigningPreferencesSection", 1
        )[1].split("private var identitiesSection", 1)[0]
        self.assertIn("availableReferences", section)
        self.assertIn("!availableReferences.contains($0.value)", section)
        self.assertIn("Unresolved Signing Preferences", section)
        self.assertIn("Choose a replacement explicitly", section)

    def test_rebinding_requires_an_explicit_picker_choice(self) -> None:
        section = CERTIFICATES.split(
            "private var unresolvedSigningPreferencesSection", 1
        )[1].split("private var identitiesSection", 1)[0]
        self.assertIn("Picker(\"Replacement certificate\"", section)
        self.assertIn(".tag(identity.stableReference)", section)
        self.assertIn('replacement == "clear" ? nil : replacement', section)
        self.assertIn("setPinnedSigningIdentityReference", section)

    def test_settings_write_validated_fingerprint_or_clear_the_pin(self) -> None:
        setter = SETTINGS.split(
            "func setPinnedSigningIdentityReference(", 1
        )[1].split("/// Writes a backup configuration", 1)[0]
        self.assertIn("normalized.count == 64", setter)
        self.assertIn("updated.signingIdentityReferencesByBundleIdentifier[bundleIdentifier] = normalized", setter)
        self.assertIn("removeValue(forKey: bundleIdentifier)", setter)
        self.assertIn("try restoreConfiguration(updated)", setter)

    def test_explicit_signing_references_remain_fail_closed(self) -> None:
        selection = SIGNING.split("private func pickIdentity(", 1)[1].split(
            "/// Revocation evidence", 1
        )[0]
        self.assertIn("The selected signing certificate is no longer stored", selection)
        self.assertIn("return match", selection)


if __name__ == "__main__":
    unittest.main()
