"""Device transport capability and teardown contract checks.

These checks guard the host-side adapter boundary. They do not claim that a
physical device transport has been exercised; that requires Apple hardware.

Copyright © 2027 KagiStore. All rights reserved.
"""
from __future__ import annotations

import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
LINK = (ROOT / "KagiStoreKit/Sources/Devices/Communication/DeviceLink.swift").read_text(encoding="utf-8")
TUNNEL = (ROOT / "KagiStoreKit/Sources/Devices/Communication/TunnelDeviceLink.swift").read_text(encoding="utf-8")
SESSION = (ROOT / "KagiStoreKit/Sources/Devices/Communication/RemoteServiceDiscoveryDeviceSession.swift").read_text(encoding="utf-8")


class DeviceLinkTransportContractTests(unittest.TestCase):
    def test_capabilities_are_negotiated_from_the_authenticated_rsd_catalogue(self) -> None:
        self.assertIn("var capabilities: DeviceLinkCapabilities { get async }", LINK)
        self.assertIn("get async", TUNNEL)
        self.assertIn("return await session.negotiatedCapabilities()", TUNNEL)
        self.assertIn("public func negotiatedCapabilities() async -> DeviceLinkCapabilities", SESSION)
        self.assertNotIn("return [.installPackage, .listInstalledApps, .removeApplication]", TUNNEL)

    def test_capability_checks_use_a_live_authenticated_session(self) -> None:
        self.assertIn("private func requireAuthenticated(", TUNNEL)
        self.assertIn("let negotiated = await session.negotiatedCapabilities()", TUNNEL)
        self.assertIn("guard negotiated.contains(capability)", TUNNEL)
        self.assertIn("try await requireAuthenticated(.installPackage", TUNNEL)
        self.assertIn("try await requireAuthenticated(.listInstalledApps", TUNNEL)
        self.assertIn("try await requireAuthenticated(.removeApplication", TUNNEL)
        self.assertIn("try await requireAuthenticated(.renewProvisioningProfile", TUNNEL)
        self.assertIn("DeviceListingUnavailability.unavailability(for: linkError)", TUNNEL)

    def test_connect_validates_the_live_route_before_reporting_ready(self) -> None:
        self.assertIn("try await session.validateRoute()", TUNNEL)
        self.assertIn("guard activeSession === session else { return false }", TUNNEL)
        self.assertIn("guard accepted else { throw DeviceLinkError.unauthenticated }", TUNNEL)

    def test_disconnect_revokes_the_authenticated_packet_route(self) -> None:
        self.assertIn("await session?.closeAndRevokeRoute()", TUNNEL)
        self.assertIn("public func closeAndRevokeRoute() async", SESSION)
        self.assertIn("await session.closeAuthenticatedRoute()", SESSION)

    def test_install_capability_requires_installation_proxy_and_afc(self) -> None:
        self.assertIn("let hasInstallationProxy", SESSION)
        self.assertIn("let hasAFC", SESSION)
        self.assertIn("if hasInstallationProxy && hasAFC", SESSION)
        self.assertIn("result.formUnion([.installPackage, .cancelInstall])", SESSION)

    def test_app_listing_is_not_reported_as_an_empty_success_on_failure(self) -> None:
        self.assertIn("return .unavailable(reason, deviceUDID: session.deviceUDID, at: Date())", TUNNEL)
        self.assertIn("A transport error is thrown; it is never converted into an empty list.", SESSION)


if __name__ == "__main__":
    unittest.main()
