from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
QUIC = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingQUICDatagramTransport.swift"
PACKET = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingNetworkExtensionPacketInterface.swift"

class RemotePairingPlatformPacketAdaptersTests(unittest.TestCase):
    def test_quic_adapter_preserves_message_boundaries(self):
        source = QUIC.read_text()
        self.assertIn("connection.send(", source)
        self.assertIn("contentContext: .defaultMessage", source)
        self.assertIn("isComplete: true", source)
        self.assertIn("connection.receiveMessage", source)

    def test_quic_adapter_has_bounded_lifecycle(self):
        source = QUIC.read_text()
        for marker in ("maximumDatagramSize", "alreadyStarted", "notReady",
                       "connection.cancel()", "func connect(timeout: TimeInterval = 12) async throws"):
            self.assertIn(marker, source)

    def test_packet_tunnel_flow_is_ipv6_only(self):
        source = PACKET.read_text()
        self.assertIn("NEPacketTunnelFlow", source)
        self.assertIn("AF_INET6", source)
        self.assertIn("flow.readPackets", source)
        self.assertIn("flow.writePackets", source)

    def test_packet_interface_handles_close_and_metadata_mismatch(self):
        source = PACKET.read_text()
        self.assertIn("pendingRead", source)
        self.assertIn("mismatchedProtocolMetadata", source)
        self.assertIn("pendingRead = nil", source)
        self.assertIn("isClosed = true", source)

if __name__ == "__main__":
    unittest.main()
