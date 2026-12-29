"""Tests for scripts/check_installation_routes.py.

The gate exists to stop the app and the site from disagreeing about how KagiStore can
be installed, and to stop either from claiming a first installation that iOS does not
permit. Each test forges one of those mistakes in a copy of the two surfaces.
"""

from __future__ import annotations

import importlib.util
import json
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent


def _load():
    spec = importlib.util.spec_from_file_location(
        "check_installation_routes", REPO_ROOT / "scripts" / "check_installation_routes.py")
    module = importlib.util.module_from_spec(spec)
    sys.modules["check_installation_routes"] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


gate = _load()


class InstallationRouteGateTests(unittest.TestCase):
    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        root = Path(self._temp.name)
        self.swift = root / "FirstInstallationEvaluator.swift"
        self.methods = root / "installation-methods.json"
        shutil.copy(gate.SWIFT, self.swift)
        shutil.copy(gate.METHODS, self.methods)
        self._originals = (gate.SWIFT, gate.METHODS)
        gate.SWIFT, gate.METHODS = self.swift, self.methods
        self.addCleanup(self._restore)

    def _restore(self) -> None:
        gate.SWIFT, gate.METHODS = self._originals

    def problems(self) -> list[str]:
        return gate.check()

    def edit_swift(self, old: str, new: str) -> None:
        text = self.swift.read_text()
        self.assertIn(old, text)
        self.swift.write_text(text.replace(old, new, 1))

    def edit_methods(self, mutate) -> None:
        data = json.loads(self.methods.read_text())
        mutate(data["methods"])
        self.methods.write_text(json.dumps(data, indent=2))


    def test_testflight_must_declare_the_processed_build_fact(self) -> None:
        self.edit_methods(lambda methods: methods[next(i for i,m in enumerate(methods) if m["id"] == "testflight")]["needs"].pop("testFlightBuildReady"))
        self.assertIn("testflight does not require website readiness fact testFlightBuildReady",
                      " ".join(self.problems()))

    def test_ad_hoc_must_declare_all_three_readiness_facts(self) -> None:
        def mutate(methods):
            item = next(m for m in methods if m["id"] == "adhoc-ota")
            item["needs"].pop("adHocIdentityReady")
        self.edit_methods(mutate)
        self.assertIn("adhoc-ota does not require website readiness fact adHocIdentityReady",
                      " ".join(self.problems()))

    def testTheRepositoryPasses(self) -> None:
        self.assertEqual(self.problems(), [])

    def testARouteTheSiteDocumentsButTheAppCannotJudgeIsRefused(self) -> None:
        self.edit_methods(lambda methods: methods.append({
            "id": "starlight-teleport", "name": "Teleport", "requires": ["a computer"],
            "computer": ["macos"], "pairing": "none", "status": "available"}))
        joined = " ".join(self.problems())
        self.assertIn("the site documents 'starlight-teleport'", joined)

    def testARouteTheAppJudgesButTheSiteNeverExplainsIsRefused(self) -> None:
        # Rename the case's raw value: the site keeps documenting jit-enable, so both
        # directions of the cross-check have something to say.
        self.edit_swift('case jitEnable = "jit-enable"', 'case jitEnable = "jit-magic"')
        joined = " ".join(self.problems())
        self.assertIn("jit-magic", joined)

    def testARouteWithoutPrerequisitesIsRefused(self) -> None:
        self.edit_methods(lambda methods: methods[0].__setitem__("requires", []))
        self.assertIn(f"{json.loads(gate.METHODS.read_text())['methods'][0]['id']} lists no prerequisites",
                      self.problems())

    def testAForgedComputerFreeSignerFreeFirstInstallIsRefused(self) -> None:
        self.edit_methods(lambda methods: methods.append({
            "id": "free-lunch", "name": "Pure magic", "requires": ["nothing at all"],
            "computer": [], "pairing": "none", "status": "available"}))
        joined = " ".join(self.problems())
        self.assertIn("no computer and no signer named", joined)

    def testAnUnknownStatusIsRefused(self) -> None:
        self.edit_methods(lambda methods: methods[0].__setitem__("status", "probably"))
        self.assertIn("has unknown status", " ".join(self.problems()))

    def testAFirstInstallationOnTheSiteMustBeOneInTheEvaluator(self) -> None:
        self.edit_swift("case .developmentBuild, .testFlight, .adHocOTA, .onDeviceSignerHandoff:",
                        "case .testFlight, .adHocOTA, .onDeviceSignerHandoff:")
        joined = " ".join(self.problems())
        self.assertIn("development-build is a first installation on the site", joined)


if __name__ == "__main__":
    unittest.main()


class AppIntegrationTests(unittest.TestCase):
    """The evaluator has to be reachable from the app, not merely correct in the library."""

    def setUp(self) -> None:
        self._temp = tempfile.TemporaryDirectory()
        self.addCleanup(self._temp.cleanup)
        app = Path(self._temp.name) / "KagiStore"
        sources = {
            "App/State/FirstInstallationStore.swift": "App/State",
            "Features/Installation/FirstInstallationSection.swift": "Features/Installation",
            "Features/Installation/InstallationView.swift": "Features/Installation",
            "App/Environment/AppEnvironment.swift": "App/Environment",
        }
        for relative, directory in sources.items():
            target = app / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(REPO_ROOT / "KagiStore" / relative, target)
        shutil.copy(REPO_ROOT / "KagiStore" / "KagiStoreApp.swift", app / "KagiStoreApp.swift")
        self.app = app
        self._original = gate.APP_ROOT
        gate.APP_ROOT = app
        self.addCleanup(self._restore)

    def _restore(self) -> None:
        gate.APP_ROOT = self._original

    def problems(self) -> list[str]:
        found: list[str] = []
        gate.check_integration(found)
        return found

    def edit(self, relative: str, old: str, new: str) -> None:
        path = self.app / relative
        text = path.read_text()
        self.assertIn(old, text)
        path.write_text(text.replace(old, new, 1))

    def testTheWiringPasses(self) -> None:
        self.assertEqual(self.problems(), [])


    def test_store_must_supply_every_route_readiness_fact(self) -> None:
        for fact in ("hasTestFlightBuildReady:", "hasMatchingAdHocIdentity:",
                     "hasAdHocDeliveryReady:"):
            with self.subTest(fact=fact):
                path = self.app / "App/State/FirstInstallationStore.swift"
                original = path.read_text()
                self.assertIn(fact, original)
                path.write_text(original.replace(fact, "missingFact:", 1))
                self.assertTrue(any(f"does not supply route fact {fact[:-1]}" in item
                                    for item in self.problems()))
                path.write_text(original)

    def testASectionThatIsNeverShownIsRefused(self) -> None:
        self.edit("Features/Installation/InstallationView.swift",
                  "FirstInstallationSection()", "")
        self.assertIn("never shows the first-installation section", " ".join(self.problems()))

    def testAStoreThatNeverInjectsIsRefused(self) -> None:
        self.edit("KagiStoreApp.swift",
                  ".environmentObject(environment.firstInstallationStore)", "")
        self.assertIn("never injects the first-installation store", " ".join(self.problems()))

    def testAStoreThatSkipsTheEvaluatorIsRefused(self) -> None:
        path = self.app / "App/State/FirstInstallationStore.swift"
        text = path.read_text().replace("FirstInstallationEvaluator.assess", "Routes.assess")
        path.write_text(text)
        self.assertIn("does not call the evaluator", " ".join(self.problems()))

    def testAnUnregisteredStoreIsRefused(self) -> None:
        self.edit("App/Environment/AppEnvironment.swift",
                  "let firstInstallationStore: FirstInstallationStore", "")
        self.assertIn("does not hold a FirstInstallationStore", " ".join(self.problems()))

    def testADuplicatedRouteIdentifierInTheAppLayerIsRefused(self) -> None:
        self.edit("Features/Installation/FirstInstallationSection.swift",
                  "struct FirstInstallationSection: View {",
                  'struct FirstInstallationSection: View {\n    let duplicated = "development-build"')
        self.assertIn("re-declares the route identifier", " ".join(self.problems()))

    def testAStoreThatOmitsAnInstallationFactIsRefused(self) -> None:
        path = self.app / "App/State/FirstInstallationStore.swift"
        text = path.read_text().replace("hasInstallablePackage:", "missingPackageFact:")
        path.write_text(text)
        self.assertIn("does not supply route fact hasInstallablePackage", " ".join(self.problems()))

    def testASectionThatJudgesRoutesItselfIsRefused(self) -> None:
        self.edit("Features/Installation/FirstInstallationSection.swift",
                  "store.refresh()", "FirstInstallationEvaluator.assess(store.facts)")
        self.assertIn("judgement belongs in KagiStoreKit", " ".join(self.problems()))
