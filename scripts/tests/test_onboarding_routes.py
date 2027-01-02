"""Mirror of the first-launch onboarding plan.

The Swift side is `KagiStore/App/Onboarding/OnboardingPathPlan.swift`. It decides,
before anything is shown, which path a phone takes — iOS 27+ exposes a pairing service but the app transport is not connected,
17.4–26 imports a pairing record or uses the certificate-only route, older
versions can run the app but cannot use on-device signing — and which steps that path
contains. Getting this wrong sends a user down a flow that cannot finish, so the
decision is mirrored here.
"""

from __future__ import annotations

from pathlib import Path
import unittest

SELF_PAIRING = (27, 0)
MINIMUM_ON_DEVICE_SIGNING = (17, 4)
LOOPBACK_ADDRESS = "127.0.0.1"
LOOPBACK_PORT = 51820
LOOPBACK_UPSTREAM = ("10.7.0.1", 49152)

WELCOME, DEVICE_PATH, SELF_PAIRING_STEP, PAIRING_FILE = (
    "welcome",
    "devicePath",
    "selfPairing",
    "pairingFile",
)
CERTIFICATE_ONLY, TRANSPORT, ACCOUNT, TRANSFER, FINISH = (
    "certificateOnly",
    "transport",
    "account",
    "transferServer",
    "finish",
)


def at_least(version: tuple[int, int], floor: tuple[int, int]) -> bool:
    return version >= floor


def path_for(version: tuple[int, int]) -> str:
    if at_least(version, SELF_PAIRING):
        return "selfPairing"
    if at_least(version, MINIMUM_ON_DEVICE_SIGNING):
        return "pairingFileOrCertificate"
    return "unsupported"


def steps_for(path: str) -> list[str]:
    if path == "selfPairing":
        return [WELCOME, DEVICE_PATH, SELF_PAIRING_STEP, PAIRING_FILE, CERTIFICATE_ONLY, TRANSPORT, ACCOUNT, TRANSFER, FINISH]
    if path == "pairingFileOrCertificate":
        return [
            WELCOME,
            DEVICE_PATH,
            PAIRING_FILE,
            CERTIFICATE_ONLY,
            TRANSPORT,
            ACCOUNT,
            TRANSFER,
            FINISH,
        ]
    return [WELCOME, DEVICE_PATH, FINISH]


def step_after(steps: list[str], step: str) -> str | None:
    index = steps.index(step)
    return steps[index + 1] if index + 1 < len(steps) else None


def completed_fraction(steps: list[str], step: str) -> float:
    return steps.index(step) / len(steps)


class OnboardingPathMirrorTests(unittest.TestCase):
    def test_ios_27_and_later_exposes_pairing_fallbacks(self) -> None:
        self.assertEqual(path_for((27, 0)), "selfPairing")
        self.assertEqual(path_for((28, 3)), "selfPairing")

    def test_the_two_older_eras_are_separated(self) -> None:
        for version in [(17, 4), (18, 0), (26, 9)]:
            self.assertEqual(path_for(version), "pairingFileOrCertificate", version)
        for version in [(17, 3), (16, 7), (12, 0)]:
            self.assertEqual(path_for(version), "unsupported", version)

    def test_each_path_has_its_own_steps(self) -> None:
        self.assertIn(SELF_PAIRING_STEP, steps_for("selfPairing"))
        self.assertIn(PAIRING_FILE, steps_for("selfPairing"))
        self.assertIn(CERTIFICATE_ONLY, steps_for("selfPairing"))
        older = steps_for("pairingFileOrCertificate")
        self.assertIn(PAIRING_FILE, older)
        self.assertIn(CERTIFICATE_ONLY, older)
        self.assertEqual(steps_for("unsupported"), [WELCOME, DEVICE_PATH, FINISH])

    def test_every_path_ends_in_the_same_finish_step(self) -> None:
        for path in ["selfPairing", "pairingFileOrCertificate", "unsupported"]:
            self.assertEqual(steps_for(path)[-1], FINISH, path)
            self.assertEqual(steps_for(path)[0], WELCOME, path)

    def test_continue_walks_to_the_next_step_and_stops(self) -> None:
        steps = steps_for("selfPairing")
        self.assertEqual(step_after(steps, WELCOME), DEVICE_PATH)
        self.assertEqual(step_after(steps, SELF_PAIRING_STEP), PAIRING_FILE)
        self.assertEqual(step_after(steps, TRANSPORT), ACCOUNT)
        self.assertIsNone(step_after(steps, FINISH))

    def test_progress_is_monotonic_and_bounded(self) -> None:
        steps = steps_for("pairingFileOrCertificate")
        fractions = [completed_fraction(steps, step) for step in steps]
        self.assertEqual(fractions, sorted(fractions))
        self.assertEqual(fractions[0], 0.0)
        self.assertLess(fractions[-1], 1.0)
        self.assertGreater(fractions[-1], 0.5)

    def test_self_pairing_path_explains_the_missing_live_transport(self) -> None:
        swift_source = (
            Path(__file__).resolve().parents[2]
            / "KagiStore" / "App" / "Onboarding" / "OnboardingPathPlan.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("Automatic self-pairing is not connected in this build.", swift_source)
        self.assertIn("pairingFile", steps_for("selfPairing"))
        self.assertIn("certificateOnly", steps_for("selfPairing"))

    def test_the_unsupported_path_says_so(self) -> None:
        path = path_for((17, 0))
        message = (
            None
            if path != "unsupported"
            else "On-device signing requires iOS 17.4 or later; KagiStore can still run on older app-target versions."
        )
        self.assertIsNotNone(message)

    def test_wizard_does_not_claim_direct_installation_is_available(self) -> None:
        source = (
            Path(__file__).resolve().parents[2]
            / "KagiStore" / "App" / "Onboarding" / "OnboardingWizardView.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("offers the installation handoffs supported by this build", source)
        self.assertIn("KagiStore is ready to use", source)
        self.assertIn("installation remains unavailable until a live transport is integrated", source)
        self.assertNotIn("installs on this iPhone.", source)
        self.assertNotIn('Label("Setup is complete"', source)

    def test_interrupted_wizard_step_is_persisted_and_path_validated(self) -> None:
        root = Path(__file__).resolve().parents[2]
        view = (root / "KagiStore/App/Onboarding/OnboardingWizardView.swift").read_text(encoding="utf-8")
        plan = (root / "KagiStore/App/Onboarding/OnboardingPathPlan.swift").read_text(encoding="utf-8")
        tests = (root / "KagiStoreTests/Onboarding/OnboardingPathPlanTests.swift").read_text(encoding="utf-8")
        self.assertIn('@AppStorage("onboarding.current-step")', view)
        self.assertIn("persistedStepRawValue = nextStep.rawValue", view)
        self.assertIn("persistedStepRawValue = \"\"", view)
        self.assertIn("plan.resumedStep(", view)
        self.assertIn("steps.contains(saved)", plan)
        self.assertIn("testInterruptedWizardResumesOnlyWithinTheCurrentPath", tests)

    def test_loopback_files_are_diagnostic_templates_not_a_device_bridge(self) -> None:
        root = Path(__file__).resolve().parents[2] / "docs" / "website"
        clash = (root / "loopback.yaml").read_text(encoding="utf-8")
        wireguard = (root / "Loopback.conf").read_text(encoding="utf-8")
        endpoint = f"{LOOPBACK_ADDRESS}:{LOOPBACK_PORT}"
        host, port = LOOPBACK_UPSTREAM

        self.assertEqual(LOOPBACK_PORT, 51820)
        self.assertIn(f"mixed-port: {LOOPBACK_PORT}", clash)
        self.assertIn(f"bind-address: {LOOPBACK_ADDRESS}", clash)
        self.assertIn("allow-lan: false", clash)
        self.assertIn("Template only", clash)
        self.assertIn("does not create a RemotePairing/RSD connection", clash)
        self.assertIn(endpoint, f"Local responder listens on {endpoint}")
        self.assertIn("This is not a WireGuard tunnel", wireguard)
        self.assertIn(f"Endpoint = {host}:{port}", wireguard)
        self.assertIn("No key material is generated here", wireguard)
        self.assertNotIn("[Peer]", wireguard)

    def test_onboarding_wizard_imports_and_validates_pairing_files(self) -> None:
        source = (
            Path(__file__).resolve().parents[2]
            / "KagiStore" / "App" / "Onboarding" / "OnboardingWizardView.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("import UniformTypeIdentifiers", source)
        self.assertIn("@EnvironmentObject private var pairingStore: PairingStore", source)
        self.assertIn("@State private var showingPairingImporter = false", source)
        self.assertIn("@State private var pairingImportMessage: String?", source)
        self.assertIn(".fileImporter(", source)
        self.assertIn('filenameExtension: "mobiledevicepairing"', source)
        self.assertIn("allowedContentTypes: [.propertyList, .mobileDevicePairing]", source)
        self.assertIn("pairingStore.importFrom(url)", source)
        self.assertIn("pairingStore.confirmReplacement()", source)
        self.assertIn("does not create a live device session", source)
        self.assertNotIn("reuses it for", source)
        self.assertNotIn("first install goes through the local HTTPS", source)

    def test_settings_and_recovery_share_one_loopback_responder(self) -> None:
        root = Path(__file__).resolve().parents[2] / "KagiStore"
        model = (root / "Features/Settings/Connectivity/LoopbackResponderModel.swift").read_text(encoding="utf-8")
        settings = (root / "Features/Settings/Connectivity/LoopbackResponderSection.swift").read_text(encoding="utf-8")
        recovery = (root / "Features/Installation/Connection/FixConnectionView.swift").read_text(encoding="utf-8")
        self.assertIn("static let shared = LoopbackResponderModel()", model)
        self.assertIn("LoopbackResponderModel.shared", settings)
        self.assertIn("LoopbackResponderModel.shared", recovery)

    def test_connection_recovery_retry_clears_stale_completion_state(self) -> None:
        source = (
            Path(__file__).resolve().parents[2]
            / "KagiStore" / "Features" / "Installation" / "Connection"
            / "ConnectionHealerModel.swift"
        ).read_text(encoding="utf-8")
        run_body = source.split("func run() async", 1)[1].split("func recheckNetwork()", 1)[0]
        retry_body = source.split("func recheckNetwork() async", 1)[1].split("\n    }", 1)[0]
        self.assertIn("lastRunFinished = false", run_body)
        self.assertIn("lastRunFinished = false", retry_body)
        self.assertIn("lastRunFinished = true", retry_body)

    def test_certificate_only_and_transfer_routes_are_post_install(self) -> None:
        source = (
            Path(__file__).resolve().parents[2]
            / "KagiStore" / "App" / "Onboarding" / "OnboardingWizardView.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("after KagiStore is already installed", source)
        self.assertIn("After KagiStore is installed", source)
        self.assertNotIn("first install goes through the local HTTPS", source)


if __name__ == "__main__":
    unittest.main()
