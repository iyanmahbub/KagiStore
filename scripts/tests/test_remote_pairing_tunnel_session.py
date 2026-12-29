"""Source contracts for the RemotePairing listener-to-TLS session coordinator."""

from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SESSION = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingTunnelSession.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Devices/RemotePairingTunnelSessionTests.swift"


class RemotePairingTunnelSessionContractTests(unittest.TestCase):
    def test_session_requires_pair_verify_before_listener_negotiation(self):
        source = SESSION.read_text(encoding="utf-8")
        self.assertIn("pairVerifySession.state == .verified", source)
        self.assertIn("authenticatedSharedSecret", source)
        self.assertIn("storedState = .negotiatingListener", source)
        self.assertIn("negotiator.start(after: pairVerifySession", source)

    def test_listener_port_is_used_only_to_start_tls_psk(self):
        source = SESSION.read_text(encoding="utf-8")
        self.assertIn("tunnelFactory(host, port, secret)", source)
        self.assertIn("storedState = .connectingTLS", source)
        self.assertIn("storedState = .ready(port: port)", source)
        self.assertIn("RemotePairingTLSPSKTunnel(", source)

    def test_cancellation_and_failures_close_transport_and_ignore_late_callbacks(self):
        source = SESSION.read_text(encoding="utf-8")
        self.assertIn("activeTunnel?.cancel()", source)
        self.assertIn("negotiator.cancel()", source)
        self.assertIn("guard storedState == .negotiatingListener else", source)
        self.assertIn("guard storedState == .connectingTLS else", source)

    def test_ready_state_is_not_installation_capability(self):
        source = SESSION.read_text(encoding="utf-8")
        self.assertIn("does not claim RSD service discovery", source)
        tests = TESTS.read_text(encoding="utf-8")
        self.assertIn("testRejectsUnverifiedPairVerifyBeforeNegotiatingListener", tests)
        self.assertIn("testCancellationIgnoresLateListenerResponse", tests)
        self.assertIn("testTLSFailureClosesNegotiatorAndTunnel", tests)


if __name__ == "__main__":
    unittest.main()
