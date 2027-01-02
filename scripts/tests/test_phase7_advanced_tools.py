"""Source-contract checks for Phase 7 advanced signing and file-transfer tools."""

from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def source(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


class Phase7AdvancedToolsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.runtime = source("KagiStoreKit/Sources/Files/Transfer/LocalFileTransferRuntime.swift")
        cls.policy = source("KagiStoreKit/Sources/Files/Transfer/LocalFileTransferServer.swift")
        cls.web_ui = source("KagiStore/Features/Files/WebManagerView.swift")
        cls.files_ui = source("KagiStore/Features/Files/FilesView.swift")
        cls.injector = source("KagiStoreKit/Sources/Tweaks/Injection/PackageInjector.swift")
        cls.deb = source("KagiStoreKit/Sources/Tweaks/Packages/DebPackageMetadata.swift")
        cls.vault_ui = source("KagiStore/Features/Tweaks/PersistentTweakVaultSection.swift")
        cls.signer = source("KagiStoreKit/Sources/Signing/Engines/Native/Signing/NativeSigner.swift")

    def test_web_manager_has_explicit_lifecycle_and_is_integrated(self) -> None:
        self.assertIn("public func start()", self.runtime)
        self.assertIn("public func stop()", self.runtime)
        self.assertIn("WebManagerView(rootDirectory: rootDirectory)", self.files_ui)
        self.assertIn("LocalFileTransferRuntime(", self.web_ui)
        self.assertIn("rootDirectory: rootDirectory, policy: policy", self.web_ui)
        self.assertIn(".onDisappear { stop() }", self.web_ui)

    def test_web_manager_is_bounded_and_rejects_unsafe_requests(self) -> None:
        for marker in (
            "maximumHeaderBytes = 32 * 1_024",
            "maximumRequestBytes = 128 * 1_024 * 1_024",
            "maximumConcurrentConnections = 8",
            "children.count <= 512",
            'headers["transfer-encoding"] == nil',
            'headers["host"] != nil',
            "values.isSymbolicLink != true",
            "fileExists(atPath: target.path)",
        ):
            self.assertIn(marker, self.runtime)
        self.assertIn("guard authorization.requiresCredential else", self.policy)
        self.assertIn("HTTP is not encrypted", self.web_ui)

    def test_web_manager_supports_authenticated_webdav_operations(self) -> None:
        for marker in (
            "case .davOptions:",
            "case .davPropfind:",
            "case .davMkcol:",
            "case .upload, .davPut:",
            "case .davGet:",
            "case .davDelete:",
        ):
            self.assertIn(marker, self.runtime)

    def test_deb_dependencies_are_parsed_resolved_and_shown(self) -> None:
        for marker in (
            'hasPrefix("control.tar")',
            'fields["depends"]',
            'fields["pre-depends"]',
            'fields["conflicts"]',
            'fields["provides"]',
            "public enum DebianVersion",
            "public enum DebDependencyResolver",
        ):
            self.assertIn(marker, self.deb)
        self.assertIn("DebDependencyResolver.resolve(batch.debPackages)", self.injector)
        self.assertIn("loadPersistentDebDependencyReview()", source(
            "KagiStore/App/State/PerAppTweakVault+PackageOptionsStore.swift"))
        self.assertIn("Selected .deb dependency review", self.vault_ui)

    def test_resource_bundles_are_validated_and_not_linked_as_dylibs(self) -> None:
        self.assertIn("isResourceBundle", self.injector)
        self.assertIn('== "BNDL"', self.injector)
        self.assertIn("resource bundle:", self.injector)
        self.assertIn("where !payload.isResourceBundle", self.injector)

    def test_existing_signing_pipeline_verifies_the_finished_package(self) -> None:
        self.assertIn("StructuralVerifier.verify(", self.signer)
        self.assertIn("SignatureVerifier.verify(", self.signer)
        self.assertIn("Deep signature verification failed", self.signer)


if __name__ == "__main__":
    unittest.main()
