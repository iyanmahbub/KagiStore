"""Contracts for the error translator, log redaction, Safe Mode and strings.

These guard the parts of the polish pass that a person only sees when something
has already gone wrong: a failure code becoming an explanation, an export that
must not carry secrets, and a launch that keeps dying. Source-level assertions
are the right tool here — the behaviour is about what the code refuses to do.
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]

TRANSLATOR = "KagiStore/Features/Settings/Diagnostics/DiagnosticErrorTranslator.swift"
REMEDIES = "KagiStore/Features/Settings/Diagnostics/DiagnosticRemediesSection.swift"
LOG_STORE = "KagiStore/Features/Settings/Diagnostics/DiagnosticLogStore.swift"
LOG_VIEW = "KagiStore/Features/Settings/Diagnostics/DiagnosticLogsView.swift"
GUARD = "KagiStore/App/State/LaunchSafetyGuard.swift"
ROOT = "KagiStore/App/Navigation/RootTabView.swift"
ENV = "KagiStore/App/Environment/AppEnvironment.swift"
SETTINGS = "KagiStore/Features/Settings/SettingsView.swift"
EN = "KagiStore/Resources/Localizations/en.lproj/Localizable.strings"
BN = "KagiStore/Resources/Localizations/bn.lproj/Localizable.strings"


def read(relative: str) -> str:
    return (REPO_ROOT / relative).read_text(encoding="utf-8")


def strings(path: str) -> dict[str, str]:
    text = read(path)
    return {
        match.group(1): match.group(2)
        for match in re.finditer(
            r'^"((?:[^"\\]|\\.)*)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;', text, re.M
        )
    }


class ErrorTranslatorTests(unittest.TestCase):
    """Every failure this app can name is named, and points at a fix."""

    CODES = (
        "1100",
        "-29004",
        "-20970",
        "InvalidHostID",
        "maximum number of App IDs",
        "does not support",
        "code signature",
        "revoked",
        "429",
        "pairing",
        "not enough disk space",
        "Developer Mode",
        "No route to host",
    )

    def test_every_known_code_is_translated(self) -> None:
        source = read(TRANSLATOR)
        for code in self.CODES:
            with self.subTest(code=code):
                self.assertIn(f'code: "{code}"', source)

    def test_each_remedy_carries_an_explanation_and_an_action(self) -> None:
        source = read(TRANSLATOR)
        # One declaration of the property, then one per entry.
        self.assertEqual(source.count("let explanationKey: String"), 1)
        self.assertGreaterEqual(source.count("explanationKey:"), len(self.CODES) + 1)
        self.assertEqual(source.count("remedy: ."), len(self.CODES))

    def test_matching_is_case_insensitive_substring(self) -> None:
        source = read(TRANSLATOR)
        self.assertIn("let haystack = message.lowercased()", source)
        self.assertIn("haystack.contains($0.code.lowercased())", source)

    def test_duplicates_collapse_and_the_newest_wins(self) -> None:
        source = read(TRANSLATOR)
        remedies = source.split("static func remedies(", 1)[1]
        self.assertIn("for message in messages.reversed()", remedies)
        self.assertIn("seen.insert(match.id).inserted", remedies)


class LogRedactionTests(unittest.TestCase):
    """Nothing leaves the device with an account or a secret in it."""

    def test_emails_keep_a_letter_and_the_domain(self) -> None:
        source = read(TRANSLATOR)
        self.assertIn("#\"([A-Za-z0-9._%+-])[A-Za-z0-9._%+-]*(@[A-Za-z0-9.-]+\\.[A-Za-z]{2,})\"#", source)
        self.assertIn('withTemplate: "$1***$2"', source)

    def test_secrets_are_masked_at_their_key(self) -> None:
        source = read(TRANSLATOR)
        self.assertIn("password|passwd|secret|token|p12[_ -]?password|authorization", source)
        self.assertIn('"$1 <redacted>"', source)
        self.assertIn("bearer\\s+[A-Za-z0-9._\\-]+", source)

    def test_the_export_path_redacts(self) -> None:
        source = read(LOG_STORE)
        self.assertIn("DiagnosticRedactor.redact(await AppDiagnosticLogger.shared.exportText())", source)
        self.assertIn("DiagnosticRedactor.redact(record.line)", source)

    def test_the_screen_explains_it(self) -> None:
        self.assertIn("Secrets are redacted before a line is stored.", read(LOG_VIEW))


class DiagnosticsWiringTests(unittest.TestCase):
    def test_the_screen_lists_remedies_with_buttons_when_it_can_route(self) -> None:
        view = read(LOG_VIEW)
        self.assertIn("DiagnosticRemediesSection(remedies: remedies, onFix: onFix)", view)
        self.assertIn("var onFix: ((DiagnosticErrorTranslator.Remedy) -> Void)?", view)
        section = read(REMEDIES)
        self.assertIn("if let onFix {", section)
        self.assertIn('accessibilityIdentifier("diagnostics.fix.', section)

    def test_settings_routes_every_remedy_somewhere_real(self) -> None:
        settings = read(SETTINGS)
        self.assertIn("DiagnosticLogsView(onFix: openDiagnosticFix)", settings)
        body = settings.split("private func openDiagnosticFix(", 1)[1]
        for case in (
            ".reauthenticateAppleID",
            ".rotateAnisette",
            ".refreshDevelopmentProfile",
            ".dropBundleExtensions",
            ".replaceCertificate",
            ".openConnectionChecks",
            ".reimportPairingRecord",
            ".waitForCooldown",
            ".freeStorage",
            ".reviewSigningMode",
        ):
            with self.subTest(case=case):
                self.assertIn(case, body)


class SafeModeTests(unittest.TestCase):
    """Three launches that do not survive five seconds change the app."""

    def test_the_thresholds_are_the_stated_ones(self) -> None:
        source = read(GUARD)
        self.assertIn("static let window: TimeInterval = 5", source)
        self.assertIn("static let launchLimit = 3", source)

    def test_only_launches_inside_the_window_count(self) -> None:
        source = read(GUARD)
        self.assertIn("let cutoff = now.timeIntervalSince1970 - window", source)
        self.assertIn("return stamps.filter { $0 >= cutoff }.sorted()", source)

    def test_survival_clears_the_record(self) -> None:
        source = read(GUARD)
        healthy = source.split("func markHealthy() {", 1)[1].split("}", 1)[0]
        self.assertIn("defaults.set([TimeInterval](), forKey: Self.stampsKey)", healthy)

    def test_safe_mode_is_entered_once_and_consumes_the_stamps(self) -> None:
        source = read(GUARD)
        self.assertIn("guard stamps.count >= Self.launchLimit else {", source)
        self.assertIn("defaults.set(true, forKey: Self.safeModeKey)", source)
        # No counter to decrement: leaving clears everything.
        clear = source.split("func clearSafeMode() {", 1)[1].split("\n    }", 1)[0]
        self.assertIn("defaults.set(false, forKey: Self.safeModeKey)", clear)
        self.assertIn("defaults.set([TimeInterval](), forKey: Self.stampsKey)", clear)

    def test_the_shell_records_the_launch_before_anything_else(self) -> None:
        root = read(ROOT)
        launch = root.split("private func prepareLaunch() async {", 1)[1].split("\n    }", 1)[0]
        statements = [
            line.strip()
            for line in launch.splitlines()
            if line.strip() and not line.strip().startswith("//")
        ]
        first = statements[0]
        self.assertEqual(first, "_ = environment.recordLaunchForSafety()")
        self.assertIn("await confirmLaunchHealth()", launch)
        self.assertIn("environment.markLaunchHealthy()", root)
        # And the banner names the state instead of pretending.
        self.assertIn('Text("Safe Mode")', root)
        self.assertIn('environment.leaveSafeMode()', root)

    def test_the_environment_publishes_the_verdict(self) -> None:
        source = read(ENV)
        self.assertIn("let launchSafetyGuard = LaunchSafetyGuard()", source)
        self.assertIn("@Published private(set) var isSafeMode = false", source)
        self.assertIn("func leaveSafeMode()", source)


class LocalizationTests(unittest.TestCase):
    """A new label is a pair of strings, not one."""

    def test_english_and_bengali_hold_the_same_keys(self) -> None:
        english = strings(EN)
        bengali = strings(BN)
        self.assertGreater(len(english), 300)
        self.assertEqual(set(english), set(bengali))

    def test_no_value_is_empty(self) -> None:
        for path in (EN, BN):
            with self.subTest(file=path):
                for key, value in strings(path).items():
                    self.assertTrue(key.strip(), "empty key")
                    self.assertTrue(value.strip(), f"empty value for {key!r}")

    def test_the_new_surfaces_are_translated(self) -> None:
        bengali = strings(BN)
        for key in (
            "Auto-Detect Copied Links",
            "Paste from Clipboard",
            "Import or Sign",
            "Browse Categories",
            "Capabilities & Safety",
            "What went wrong",
            "Safe Mode",
            "Sign in again",
            "Rotate machine identity",
            "Drop extensions to save App IDs",
        ):
            with self.subTest(key=key):
                self.assertIn(key, bengali)
                self.assertNotEqual(bengali[key], key, f"{key!r} was not translated")


if __name__ == "__main__":
    unittest.main()
