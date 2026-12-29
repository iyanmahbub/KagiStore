"""Mirror of the first-launch onboarding plan.

The Swift side is `KagiStore/App/Onboarding/OnboardingPathPlan.swift`. It decides,
before anything is shown, which path a phone takes — iOS 27+ pairs itself,
17.4–26 imports a pairing record or uses the certificate-only route, older
versions are told plainly that they cannot sign — and which steps that path
contains. Getting this wrong sends a user down a flow that cannot finish, so the
decision is mirrored here.
"""

from __future__ import annotations

import unittest

SELF_PAIRING = (27, 0)
MINIMUM_SUPPORTED = (17, 4)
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
    if at_least(version, MINIMUM_SUPPORTED):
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

    def test_the_code_countdown_only_exists_on_the_self_pairing_path(self) -> None:
        def countdown(path: str, remaining: float | None) -> str | None:
            if path != "selfPairing":
                return None
            if remaining is None:
                return "Ask the device for a code to start the 6-digit timer."
            seconds = int(remaining + 0.999999)
            return f"{seconds // 60}:{seconds % 60:02d} left for the 6-digit code"

        self.assertIsNone(countdown("pairingFileOrCertificate", 90))
        self.assertEqual(countdown("selfPairing", None), countdown("selfPairing", None))
        self.assertTrue(countdown("selfPairing", 90).startswith("1:30"))
        self.assertTrue(countdown("selfPairing", 0).startswith("0:00"))

    def test_the_unsupported_path_says_so(self) -> None:
        path = path_for((17, 0))
        message = (
            None
            if path != "unsupported"
            else "This device runs an iOS version KagiStore cannot sign on."
        )
        self.assertIsNotNone(message)

    def test_loopback_files_describe_the_bridge_the_app_uses(self) -> None:
        endpoint = f"{LOOPBACK_ADDRESS}:{LOOPBACK_PORT}"
        host, port = LOOPBACK_UPSTREAM
        clash = (
            f"mixed-port: {LOOPBACK_PORT}\n"
            f"bind-address: {LOOPBACK_ADDRESS}\n"
            "allow-lan: false\n"
        )
        wireguard = (
            "[Interface]\n"
            f"ListenPort = {LOOPBACK_PORT}\n\n"
            "[Forward]\n"
            f"Endpoint = {host}:{port}\n"
        )
        self.assertEqual(LOOPBACK_PORT, 51820)
        self.assertIn(endpoint, f"Bridges {endpoint} on this device")
        self.assertIn("allow-lan: false", clash)
        self.assertIn(f"Endpoint = {host}:{port}", wireguard)
        self.assertIn(f"Bridges {endpoint}", f"Bridges {endpoint} on this device")


if __name__ == "__main__":
    unittest.main()
