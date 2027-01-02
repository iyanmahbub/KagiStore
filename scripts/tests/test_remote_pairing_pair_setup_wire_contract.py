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
PAIRING_RECORD = ROOT / "KagiStoreKit/Sources/Devices/Pairing/PairingRecord.swift"
PAIRING_VIEW = ROOT / "KagiStore/Features/Tools/PairingView.swift"
PIP = ROOT / "KagiStore/Features/Tools/RemotePairingPairingPictureInPicture.swift"
INFO = ROOT / "KagiStore/Resources/Info.plist"
SIMULATOR = ROOT / "scripts/tests/remote_pairing_device_simulator.py"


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

    def test_independent_simulator_covers_both_proofs_and_m6_signature(self) -> None:
        source = SIMULATOR.read_text(encoding="utf-8")
        self.assertIn("receive_tlv(0x02)", source)
        self.assertIn("receive_tlv(0x04)", source)
        self.assertIn("receive_tlv(0x06)", source)
        self.assertIn("M4 SRP server proof did not verify", source)
        self.assertIn("Ed25519PublicKey.from_public_bytes(host_public_key).verify", source)
        self.assertIn("ChaCha20Poly1305(encryption_key).decrypt", source)

    def test_remote_pairing_export_omits_peer_local_metadata(self) -> None:
        source = PAIRING_RECORD.read_text(encoding="utf-8")
        self.assertIn('"peer_udid", "peer_identifier", "peer_name"', source)
        self.assertIn('if format == .remotePairing:', source)

    def test_pairing_card_is_real_sample_buffer_pip_without_audio_keepalive(self) -> None:
        source = PIP.read_text(encoding="utf-8")
        view = PAIRING_VIEW.read_text(encoding="utf-8")
        self.assertIn("AVSampleBufferDisplayLayer", source)
        self.assertIn("AVPictureInPictureSampleBufferPlaybackDelegate", source)
        self.assertIn("CMSampleBufferCreateReadyWithImageBuffer", source)
        self.assertIn("setCategory(", source)
        self.assertIn(".playback", source)
        self.assertNotIn("AVAudioPlayerNode", source)
        self.assertNotIn("scheduleBuffer", source)
        self.assertIn("<string>audio</string>", INFO.read_text(encoding="utf-8"))
        self.assertIn("pictureInPictureControllerShouldProhibitBackgroundAudioPlayback", source)
        self.assertIn("requestStart()", view)
        self.assertIn("Show pairing code over Settings", view)

    def test_saved_self_pairing_can_retry_discovery_without_repairing(self) -> None:
        source = PAIRING_VIEW.read_text(encoding="utf-8")
        self.assertIn("Retry connection to paired device", source)
        self.assertIn("retrySelfPairingConnection()", source)
        self.assertIn("connectSavedSelfPairing(deviceUDID:", source)
        self.assertIn("trustPin.peerIdentifier", source)
        self.assertIn("pendingSelfPairingDeviceUDID = nil", source)

    def test_wire_role_regression_does_not_accept_both_origins(self) -> None:
        source = HOST.read_text(encoding="utf-8")
        self.assertNotIn("guard envelope.origin == .device else", source)
        self.assertEqual(source.count("guard envelope.origin == .host else"), 1)


if __name__ == "__main__":
    unittest.main()
