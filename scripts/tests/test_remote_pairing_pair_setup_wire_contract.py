"""Wire-role regression checks for the iOS Settings-initiated Pair-Setup host.

The independent device-role simulator lives at
scripts/tests/remote_pairing_device_simulator.py. This small test guards the
role labels and sequence direction that are easy to invert in the listener.
"""
from __future__ import annotations

import pathlib
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
HOST = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingSelfPairingHost.swift"
FRAME = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingFrame.swift"


class PairSetupWireRoleTests(unittest.TestCase):
    def test_listener_accepts_the_connecting_settings_host_role(self) -> None:
        source = HOST.read_text(encoding="utf-8")
        self.assertIn("RemotePairingSequenceMonitor(peer: .host)", source)
        self.assertIn("guard envelope.origin == .host else", source)
        self.assertIn('"originatedBy": .string(RemotePairingEnvelope.Origin.device.rawValue)', source)

    def test_device_role_sends_handshake_as_host(self) -> None:
        source = FRAME.read_text(encoding="utf-8")
        request = source[source.index("public enum RemotePairingHandshakeRequest"):]
        self.assertIn("RemotePairingEnvelope.Origin.host.rawValue", request)

    def test_wire_role_regression_does_not_accept_both_origins(self) -> None:
        source = HOST.read_text(encoding="utf-8")
        self.assertNotIn("guard envelope.origin == .device else", source)
        self.assertEqual(source.count("guard envelope.origin == .host else"), 1)


if __name__ == "__main__":
    unittest.main()
