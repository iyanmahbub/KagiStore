"""Contracts for inbound `kagistore://` links and the signing vocabulary.

A link is a request, not an order. It arrives from a web page, a message, a QR
code or another device, and the forms that matter change what this device will do
next: install a package, add a feed, import a signing certificate, trust a pairing
record. These assertions pin the two properties that make that safe — the parser
accepts exactly the documented forms with their size limits, and nothing
state-changing is applied until the person confirms it — plus the vocabulary the
UI and the code use for signing backends.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

ROUTER = "KagiStore/App/Routing/DeepLinkRouter.swift"
ENV = "KagiStore/App/Environment/AppEnvironment.swift"
ROOT_VIEW = "KagiStore/App/Navigation/RootTabView.swift"
SIGNING_ADAPTER = "KagiStoreKit/Sources/Signing/Contracts/SigningPipelineAdapter.swift"
SIGNING_MODE = "KagiStore/Features/Signing/SigningModeView.swift"
PAGES = ".github/workflows/pages.yml"
EN = "KagiStore/Resources/Localizations/en.lproj/Localizable.strings"
BN = "KagiStore/Resources/Localizations/bn.lproj/Localizable.strings"


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


class LinkFormsTests(unittest.TestCase):
    def setUp(self) -> None:
        self.router = read(ROUTER)

    def test_the_documented_forms_are_parsed(self) -> None:
        for host in ('case "install":', 'case "source", "addsource":',
                     'case "certificate":', 'case "pair", "pairing", "pairingfile",'):
            self.assertIn(host, self.router)

    def test_install_and_source_links_must_be_https(self) -> None:
        # A cleartext package link can be rewritten in transit; the parser refuses
        # it rather than trusting the sender.
        install = self.router[self.router.index('case "install":'):]
        install = install[: install.index('case "source"')]
        self.assertIn('target.scheme?.lowercased() == "https"', install)
        self.assertIn("target.user == nil", install)
        self.assertIn("target.password == nil", install)

    def test_a_pairing_record_arrives_as_bytes_not_as_a_path(self) -> None:
        self.assertIn("case pairingRecord(data: Data)", self.router)
        self.assertIn("return .pairingRecord(data: data)", self.router)
        # A bare `kagistore://pairing` still means "open the pairing screen".
        self.assertIn("return .route(.pairing)", self.router)

    def test_both_payload_forms_are_bounded_before_decoding(self) -> None:
        # The string is checked before base64 decoding, so a hostile link cannot
        # make the app allocate first and apply a size limit second.
        self.assertGreaterEqual(self.router.count("raw.count <= PairingRecord.maximumImportSize * 2"), 2)
        self.assertGreaterEqual(self.router.count("data.count <= PairingRecord.maximumImportSize"), 2)

    def test_a_certificate_link_carries_a_password_only_when_the_link_does(self) -> None:
        self.assertIn('password: query("password") ?? ""', self.router)


class ConfirmationTests(unittest.TestCase):
    def setUp(self) -> None:
        self.env = read(ENV)

    def test_state_changing_actions_are_held_for_confirmation(self) -> None:
        start = self.env.index(
            "case .installRemote, .addSource, .certificate, .pairingRecord:")
        held = self.env[start: self.env.index("case .refresh:", start)]
        self.assertIn("pendingInboundRequest = inboundRequest(for: action)", held)
        self.assertNotIn("AppNavigation.apply", held)

    def test_the_environment_never_applies_a_link_on_its_own(self) -> None:
        # The only call site of the applier for inbound links is the confirm path.
        self.assertEqual(self.env.count("await AppNavigation.apply(request.action"), 1)
        self.assertIn("func confirmPendingInboundRequest()", self.env)

    def test_refusing_a_link_says_so(self) -> None:
        self.assertIn("func discardPendingInboundRequest()", self.env)
        self.assertIn("Nothing was changed.", self.env)

    def test_each_action_is_described_in_its_own_words(self) -> None:
        for title in ("Install a package from a link?", "Add a source from a link?",
                      "Import a signing certificate from a link?",
                      "Trust a pairing record from a link?"):
            self.assertIn(title, self.env, title)

    def test_the_root_view_asks_before_anything_changes(self) -> None:
        view = read(ROOT_VIEW)
        self.assertIn("pendingInboundRequest", view)
        self.assertIn("environment.confirmPendingInboundRequest()", view)
        self.assertIn("environment.discardPendingInboundRequest()", view)

    def test_a_pairing_record_uses_the_one_import_path(self) -> None:
        view = read(ROOT_VIEW)
        self.assertIn("case .pairingRecord(let data):", view)
        self.assertIn("environment.pairingStore.importFrom(url)", view)
        # Written with file protection, then removed.
        self.assertIn(".completeFileProtection", view)


class VocabularyTests(unittest.TestCase):
    SIGNING_FILES = (SIGNING_ADAPTER, SIGNING_MODE)

    def test_the_signing_subsystem_says_backend(self) -> None:
        for relative in self.SIGNING_FILES:
            text = read(relative).lower()
            self.assertNotIn("signing engine", text, relative)
            self.assertNotIn("another engine", text, relative)

    def test_the_protocol_names_the_concrete_signer_a_backend(self) -> None:
        adapter = read(SIGNING_ADAPTER)
        self.assertIn("var backend: SigningPipelineIdentifier { get }", adapter)
        self.assertNotIn("var engine: SigningPipelineIdentifier", adapter)
        self.assertIn("allBackendsFailed", adapter)
        self.assertNotIn("allEnginesFailed", adapter)

    def test_the_ui_offers_signing_backends(self) -> None:
        self.assertIn("Signing backend", read(SIGNING_MODE))

    def test_both_languages_carry_the_words(self) -> None:
        for path in (EN, BN):
            text = read(path)
            self.assertIn('"Signing backend" = ', text, path)
            self.assertIn('"Signing backends" = ', text, path)
            self.assertNotIn('"Signing engine"', text, path)

    def test_the_prompt_strings_exist_in_both_languages(self) -> None:
        for key in ("Install a package from a link?", "Add a source from a link?",
                    "Import a signing certificate from a link?",
                    "Trust a pairing record from a link?", "Open this link?"):
            for path in (EN, BN):
                self.assertIn(f'"{key}" = ', read(path), f"{path}: {key}")


class PagesPolicyTests(unittest.TestCase):
    def test_any_branch_deploys(self) -> None:
        pages = read(PAGES)
        self.assertIn('branches: ["**"]', pages)
        self.assertNotIn("branches: [dev, main, master]", pages)
        # No deployment gate of our own: validation, then deploy.
        deploy = pages[pages.index("\n  deploy:"):]
        self.assertIn("needs: validate", deploy)
        self.assertNotIn("if: ${{ needs.validate.outputs", deploy)
        self.assertIn("name: github-pages", deploy)

    def test_the_environment_caveat_is_stated_rather_than_hidden(self) -> None:
        pages = read(PAGES)
        self.assertIn("No restriction", pages)
        self.assertIn("::warning title=Environment policy::", pages)


if __name__ == "__main__":
    unittest.main()
