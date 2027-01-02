"""Contract tests for the Phase 2 adapter protocols.

These read the Swift sources as text: nothing here compiles Swift. What they hold is that
the adapter vocabulary matches the website registry exactly, that the protocols stay behind
the existing kit boundary, and that a fallback is never taken unless it was asked for.
"""

from __future__ import annotations

import importlib.util
import json
import re
import sys
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent.parent
ADAPTERS = {
    "install-method": REPO_ROOT / "KagiStoreKit" / "Sources" / "Installation" / "Adapters" / "InstallMethodAdapter.swift",
    "source-feed": REPO_ROOT / "KagiStoreKit" / "Sources" / "Sources" / "Adapters" / "SourceFeedAdapter.swift",
    "signing-engine": REPO_ROOT / "KagiStoreKit" / "Sources" / "Signing" / "Contracts" / "SigningPipelineAdapter.swift",
}
PROTOCOLS = {"install-method": "InstallMethodAdapter", "source-feed": "SourceFeedAdapter",
             "signing-engine": "SigningPipelineAdapter"}


def _load(name: str, relative: str):
    spec = importlib.util.spec_from_file_location(name, REPO_ROOT / relative)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    assert spec.loader is not None
    spec.loader.exec_module(module)
    return module


site = _load("check_site_data", "scripts/check_site_data.py")


def raw_values(text: str, type_name: str) -> set[str]:
    """The raw values of a string enum, including its default-cased cases."""
    block = text[text.index(f"enum {type_name}"):]
    block = block[: block.index("\n}")]
    named = set(re.findall(r'case \w+ = "([a-z0-9-]+)"', block))
    plain = set(re.findall(r"^    case (\w+)$", block, flags=re.MULTILINE))
    return named | plain


class AdapterFilesTests(unittest.TestCase):
    def test_every_adapter_file_exists(self) -> None:
        for label, path in ADAPTERS.items():
            self.assertTrue(path.is_file(), label)

    def test_each_file_declares_its_sendable_protocol(self) -> None:
        for label, path in ADAPTERS.items():
            text = path.read_text(encoding="utf-8")
            self.assertIn(f"public protocol {PROTOCOLS[label]}: Sendable", text, label)

    def test_no_adapter_adds_a_binary_dependency(self) -> None:
        for label, path in ADAPTERS.items():
            imports = re.findall(r"^import (\w+)", path.read_text(encoding="utf-8"), flags=re.MULTILINE)
            self.assertEqual(set(imports), {"Foundation"}, f"{label} imports {imports}")


class VocabularyTests(unittest.TestCase):
    def test_the_route_stage_matches_the_registry(self) -> None:
        text = ADAPTERS["install-method"].read_text(encoding="utf-8")
        self.assertEqual(raw_values(text, "InstallRouteStage"), site.STAGES)

    def test_every_handoff_interface_the_site_accepts_is_declared(self) -> None:
        text = ADAPTERS["install-method"].read_text(encoding="utf-8")
        self.assertEqual(raw_values(text, "InstallHandoffInterface"), site.HANDOFF_INTERFACES)

    def test_the_registry_only_uses_declared_interfaces(self) -> None:
        registry = json.loads(
            (REPO_ROOT / "docs" / "website" / "data" / "installation-methods.json").read_text())
        text = ADAPTERS["install-method"].read_text(encoding="utf-8")
        declared = raw_values(text, "InstallHandoffInterface")
        for method in registry["methods"]:
            self.assertIn(method["handoff"]["interface"], declared, method["id"])

    def test_sending_and_returning_interfaces_match_the_site_rules(self) -> None:
        text = ADAPTERS["install-method"].read_text(encoding="utf-8")
        sending = raw_values(text, "InstallHandoffInterface")
        for entry in ({"interface": "xcode", "sendsPackage": True, "returnsPackage": False},):
            self.assertNotIn(entry["interface"], site.SENDING_INTERFACES)
        self.assertTrue(site.SENDING_INTERFACES <= sending)
        self.assertTrue(site.RETURNING_INTERFACES <= sending)


class RoutingContractTests(unittest.TestCase):
    def test_a_fallback_is_opt_in(self) -> None:
        text = ADAPTERS["signing-engine"].read_text(encoding="utf-8")
        self.assertIn("allowFallback: Bool = false", text)

    def test_selection_refuses_when_no_engine_declares_the_capabilities(self) -> None:
        text = ADAPTERS["signing-engine"].read_text(encoding="utf-8")
        self.assertIn("case noCapablePipeline(missing: SigningCapabilities)", text)
        self.assertIn("guard let best = capable.first else", text)

    def test_the_handoff_contract_cannot_claim_installation(self) -> None:
        text = ADAPTERS["install-method"].read_text(encoding="utf-8")
        self.assertNotIn("installed", text.lower().replace("not installed", ""))
        self.assertIn("unverifiedPackage", text)


if __name__ == "__main__":
    unittest.main()
