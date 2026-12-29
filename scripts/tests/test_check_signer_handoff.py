"""Tests for scripts/check_signer_handoff.py — one forged mistake per test."""

from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load():
    spec = importlib.util.spec_from_file_location(
        "check_signer_handoff", REPO_ROOT / "scripts" / "check_signer_handoff.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules["check_signer_handoff"] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


gate = _load()


class SignerHandoffGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        self.root = Path(self._temp.name)
        self.files = {}
        for name, source in (
            ("HANDOFF", gate.HANDOFF),
            ("STORE", gate.STORE),
            ("SECTION", gate.SECTION),
            ("ENVIRONMENT", gate.ENVIRONMENT),
            ("INJECTION", gate.INJECTION),
            ("INSTALL_VIEW", gate.INSTALL_VIEW),
        ):
            target = self.root / f"{name}.swift"
            target.write_text(source.read_text(encoding="utf-8"))
            self.files[name] = target
        self._originals = {name: getattr(gate, name) for name in self.files}
        for name, path in self.files.items():
            setattr(gate, name, path)
        # The gate also reads the documentation by absolute path; keep the real one.
        self.addCleanup(self._restore)

    def _restore(self) -> None:
        for name, original in self._originals.items():
            setattr(gate, name, original)

    def problems(self) -> list[str]:
        return gate.check()

    def edit(self, name: str, old: str, new: str) -> None:
        path = self.files[name]
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1))

    def testTheRepositoryPasses(self) -> None:
        self.assertEqual(self.problems(), [])

    def testASchemeProbeIsRefused(self) -> None:
        self.edit("STORE", "func markSent", "func probe() { _ = UIApplication.shared.open(URL(string: \"x://\")!) }\n\n    func markSent")
        self.assertIn("not a documented interface", " ".join(self.problems()))

    def testAValidatorThatSkipsTheSignatureIsRefused(self) -> None:
        self.edit("HANDOFF", "guard profile.signatureVerified else {", "guard true else {")
        self.assertIn("never checks signatureVerified", " ".join(self.problems()))

    def testAStageThatClaimsInstallationIsRefused(self) -> None:
        self.edit("HANDOFF", "public var isInstallationEvidence: Bool { false }",
                  "public var isInstallationEvidence: Bool { true }")
        self.assertIn("may claim installation", " ".join(self.problems()))

    def testAStoreThatSkipsRevalidationIsRefused(self) -> None:
        self.edit("STORE", "SignerHandoffValidator().validateReturned(url, against: record)",
                  "record")
        self.assertIn("never re-validates a returned package", " ".join(self.problems()))

    def testASectionThatInspectsItselfIsRefused(self) -> None:
        self.edit("SECTION", "struct SignerHandoffSection: View {",
                  "struct SignerHandoffSection: View {\n    let service = IPAInspectionService()")
        self.assertIn("inspects packages itself", " ".join(self.problems()))

    def testAWrongStageNameIsRefused(self) -> None:
        self.edit("HANDOFF", "    case awaitingSigner\n", "    case waiting\n")
        self.assertIn("missing 'awaitingSigner'", " ".join(self.problems()))

    def testAnUninjectedStoreIsRefused(self) -> None:
        self.edit("INJECTION", ".environmentObject(environment.signerHandoffStore)", "")
        self.assertIn("never injects the signer handoff store", " ".join(self.problems()))

    def testASectionThatIsNeverShownIsRefused(self) -> None:
        self.edit("INSTALL_VIEW", "SignerHandoffSection()", "")
        self.assertIn("never shows the signer handoff", " ".join(self.problems()))


if __name__ == "__main__":
    unittest.main()
