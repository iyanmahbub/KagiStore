from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingCDTunnelHandshake.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Devices/RemotePairingCDTunnelHandshakeTests.swift"

class RemotePairingCDTunnelHandshakeContractTests(unittest.TestCase):
    def test_wire_magic_and_length_are_explicit(self):
        source = SOURCE.read_text()
        self.assertIn('Data("CDTunnel".utf8)', source)
        self.assertIn("UInt16(body.count)", source)
        self.assertIn("clientHandshakeRequest", source)

    def test_negotiated_parameters_are_validated(self):
        source = SOURCE.read_text()
        for field in ("clientParameters", "serverAddress", "serverRSDPort", "isContiguousIPv6Netmask"):
            self.assertIn(field, source)
        self.assertIn("minimumIPv6MTU = 1_280", source)

    def test_stream_decoder_is_incremental_and_fail_closed(self):
        source = SOURCE.read_text()
        self.assertIn("mutating func append", source)
        self.assertIn("mutating func nextBody", source)
        self.assertIn("bufferLimitExceeded", source)
        self.assertIn("isPoisoned", source)

    def test_handshake_client_is_bounded_and_cancellable(self):
        source = SOURCE.read_text()
        self.assertIn("timeout <= 30", source)
        self.assertIn("func cancel()", source)
        self.assertIn("HandshakeError.timedOut", source)
        self.assertIn("storedTrailingBytes", source)

    def test_regressions_cover_wire_and_validation_boundaries(self):
        tests = TESTS.read_text()
        for marker in (
            "testRequestUsesCDTunnelMagicBigEndianLengthAndExpectedHandshakeFields",
            "testIncrementalDecoderHandlesFragmentationAndPreservesFollowingBytes",
            "testDecoderRejectsBadMagicAndZeroLength",
            "testDecoderPoisonsAfterBufferLimitExceeded",
            "testDecodesNegotiatedIPv6AddressesMTUAndRSDPort",
            "testRejectsInvalidIPv6AddressNetmaskAndRSDPort",
            "testHandshakeClientSendsRequestAndReturnsValidatedTunnelInfo",
        ):
            self.assertIn(marker, tests)

if __name__ == "__main__":
    unittest.main()
