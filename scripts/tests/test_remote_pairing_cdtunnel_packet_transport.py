from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingCDTunnelPacketTransport.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Devices/RemotePairingCDTunnelPacketTransportTests.swift"

class RemotePairingCDTunnelPacketTransportContractTests(unittest.TestCase):
    def test_packet_boundary_is_datagram_oriented(self):
        source = SOURCE.read_text()
        self.assertIn("func sendPacket(_ packet: Data) async throws", source)
        self.assertIn("func receivePacket() async throws -> Data?", source)
        normalized = " ".join(source.replace("///", " ").split())
        self.assertIn("preserve datagram boundaries", normalized)

    def test_ipv6_header_and_mtu_are_validated(self):
        source = SOURCE.read_text()
        for marker in ("headerByteCount = 40", "unsupportedIPVersion",
                       "unsupportedJumbogram", "payloadLengthMismatch",
                       "packetExceedsMTU"):
            self.assertIn(marker, source)

    def test_bridge_owns_two_directions_and_cleanup(self):
        source = SOURCE.read_text()
        for marker in ("forwardHostPackets", "forwardDevicePackets",
                       "hostToDeviceTask", "deviceToHostTask",
                       "transport.close()", "packetInterface.close()"):
            self.assertIn(marker, source)

    def test_tests_cover_packet_validation_boundaries(self):
        tests = TESTS.read_text()
        for marker in ("testValidatesIPv6HeaderAndReturnsMetadata",
                       "testRejectsShortAndNonIPv6Packets",
                       "testRejectsJumbogramsAndMismatchedPayloadLength",
                       "testRejectsPacketsLargerThanNegotiatedMTU",
                       "testRejectsMTUBelowIPv6Minimum"):
            self.assertIn(marker, tests)

if __name__ == "__main__":
    unittest.main()
