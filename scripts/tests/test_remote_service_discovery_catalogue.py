from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
SOURCE = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemoteServiceDiscoveryCatalogue.swift"
TESTS = ROOT / "KagiStoreKit/Tests/Devices/RemoteServiceDiscoveryCatalogueTests.swift"

class RemoteServiceDiscoveryCatalogueContractTests(unittest.TestCase):
    def test_catalogue_is_payload_only_and_does_not_claim_transport(self):
        source = SOURCE.read_text()
        self.assertIn("does not implement RemoteXPC framing", source)
        self.assertIn("decodeHandshakePayload", source)
        self.assertIn("maximumServiceCount = 512", source)

    def test_catalogue_validates_advertised_service_metadata(self):
        source = SOURCE.read_text()
        self.assertIn("invalidServicePort", source)
        self.assertIn("invalidServiceProperties", source)
        self.assertIn("UsesRemoteXPC", source)
        self.assertIn("service(named name: String)", source)

    def test_regressions_cover_valid_and_invalid_handshakes(self):
        tests = TESTS.read_text()
        for marker in (
            "testDecodesDevicePropertiesAndBothAdvertisedServiceTransports",
            "testRejectsWrongMessageTypeAndMalformedPayload",
            "testRejectsMissingPropertiesAndServices",
            "testRejectsInvalidPortsAndMalformedServiceMetadata",
            "testRejectsUnsupportedProtocolVersion",
        ):
            self.assertIn(marker, tests)

if __name__ == "__main__":
    unittest.main()
