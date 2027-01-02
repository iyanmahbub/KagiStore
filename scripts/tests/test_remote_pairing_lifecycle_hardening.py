"""Source-contract checks for the remaining Unit 4 lifecycle hardening.

These checks are intentionally authored but are not executed until the user's
12-unit implementation freeze is lifted.
"""
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[2]
HOST = ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingSelfPairingHost.swift"
VIEW = ROOT / "KagiStore/Features/Tools/PairingView.swift"
CONTROLLER = ROOT / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
REGISTRY = ROOT / "KagiStoreKit/Sources/Devices/Registry/DeviceRegistry.swift"
LINK = ROOT / "KagiStoreKit/Sources/Devices/Communication/DeviceLink.swift"


class RemotePairingLifecycleHardeningTests(unittest.TestCase):
    def test_pairable_host_is_wifi_local_only_and_single_peer(self):
        source = HOST.read_text(encoding="utf-8")
        self.assertIn("parameters.requiredInterfaceType = .wifi", source)
        self.assertIn("parameters.acceptLocalOnly = true", source)
        self.assertIn("listener.newConnectionLimit = 1", source)
        self.assertIn("listener.serviceRegistrationUpdateHandler", source)

    def test_host_reports_advertisement_readiness_and_withdrawal(self):
        source = HOST.read_text(encoding="utf-8")
        for fragment in (
            "case .ready:",
            "case .waiting(let error):",
            "case .failed(let error):",
            "case .cancelled:",
            "Bonjour advertisement withdrawn.",
        ):
            self.assertIn(fragment, source)

    def test_pairing_ui_surfaces_listener_state(self):
        source = VIEW.read_text(encoding="utf-8")
        self.assertIn("onStatus: { message in", source)
        self.assertIn("selfPairingStatus = message", source)

    def test_tunnel_start_is_serialized_per_device(self):
        source = CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("private static var startsInProgress: Set<String> = []", source)
        self.assertIn("Self.startsInProgress.insert(startKey).inserted", source)
        self.assertIn("defer { Self.startsInProgress.remove(startKey) }", source)
        self.assertIn("case connectionAlreadyStarting", source)

    def test_only_transient_start_timeouts_are_retried(self):
        source = CONTROLLER.read_text(encoding="utf-8")
        self.assertIn("private func startProviderWithRetry(", source)
        self.assertIn("for attempt in 0..<3", source)
        self.assertIn("case ControllerError.connectionTimedOut = error", source)
        self.assertIn("try await stop(deviceUDID: deviceUDID)", source)
        self.assertIn("try await Self.reload(manager)", source)

    def test_legacy_and_remote_pairing_credentials_remain_distinct(self):
        registry = REGISTRY.read_text(encoding="utf-8")
        link = LINK.read_text(encoding="utf-8")
        self.assertIn("case lockdown", registry)
        self.assertIn("case remotePairing", registry)
        self.assertIn("There is no .trusted state.", registry)
        self.assertIn("public struct NullDeviceLink", link)
        self.assertIn("throw DeviceLinkError.transportUnavailable", link)


if __name__ == "__main__":
    unittest.main()
