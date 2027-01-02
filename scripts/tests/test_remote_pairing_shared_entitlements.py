from pathlib import Path
import plistlib
import unittest


ROOT = Path(__file__).resolve().parents[2]


def read_plist(relative_path: str) -> dict:
    with (ROOT / relative_path).open("rb") as handle:
        return plistlib.load(handle)


class RemotePairingSharedEntitlementsTests(unittest.TestCase):
    def test_host_and_provider_publish_the_same_shared_keychain_group(self):
        host_info = read_plist("KagiStore/Resources/Info.plist")
        provider_info = read_plist("Extensions/PacketTunnel/Info.plist")
        host_entitlements = read_plist("KagiStore/Resources/KagiStore.entitlements")
        provider_entitlements = read_plist(
            "Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements"
        )

        expected_group = "$(AppIdentifierPrefix)$(APP_BUNDLE_ID).shared"
        self.assertEqual(host_info.get("KagiSharedKeychainAccessGroup"), expected_group)
        self.assertEqual(provider_info.get("KagiSharedKeychainAccessGroup"), expected_group)
        self.assertIn(
            expected_group,
            host_entitlements.get("keychain-access-groups", []),
        )
        self.assertIn(
            expected_group,
            provider_entitlements.get("keychain-access-groups", []),
        )

    def test_host_and_provider_share_the_same_app_group(self):
        host_info = read_plist("KagiStore/Resources/Info.plist")
        provider_info = read_plist("Extensions/PacketTunnel/Info.plist")
        host_entitlements = read_plist("KagiStore/Resources/KagiStore.entitlements")
        provider_entitlements = read_plist(
            "Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements"
        )

        expected_group = "$(APP_GROUP_ID)"
        self.assertEqual(host_info.get("KagiApplicationGroupIdentifier"), expected_group)
        self.assertEqual(provider_info.get("KagiApplicationGroupIdentifier"), expected_group)
        self.assertIn(expected_group, host_entitlements.get(
            "com.apple.security.application-groups", []
        ))
        self.assertIn(expected_group, provider_entitlements.get(
            "com.apple.security.application-groups", []
        ))

    def test_packet_tunnel_target_is_embedded_by_the_host_app(self):
        project = (ROOT / "project.yml").read_text(encoding="utf-8")
        self.assertIn("  KagiStorePacketTunnel:", project)
        self.assertIn("      - target: KagiStorePacketTunnel\n        embed: true", project)
        host_entitlements = read_plist("KagiStore/Resources/KagiStore.entitlements")
        provider_entitlements = read_plist(
            "Extensions/PacketTunnel/KagiStorePacketTunnel.entitlements"
        )
        for entitlements in (host_entitlements, provider_entitlements):
            self.assertIn(
                "packet-tunnel-provider",
                entitlements.get("com.apple.developer.networking.networkextension", []),
            )
        self.assertIn(
            "PRODUCT_BUNDLE_IDENTIFIER: $(APP_BUNDLE_ID).packet-tunnel",
            project,
        )
        provider_info = read_plist("Extensions/PacketTunnel/Info.plist")
        self.assertEqual(
            provider_info.get("NSExtension", {}).get("NSExtensionPointIdentifier"),
            "com.apple.networkextension.packet-tunnel",
        )
        self.assertEqual(
            provider_info.get("NSExtension", {}).get("NSExtensionPrincipalClass"),
            "$(PRODUCT_MODULE_NAME).RemotePairingPacketTunnelProvider",
        )
        provider_source = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("NEPacketTunnelProvider", provider_source)
        self.assertIn("override func startTunnel(", provider_source)
        self.assertIn("override func stopTunnel(", provider_source)
        self.assertIn("override func handleAppMessage(", provider_source)

    def test_peer_trust_ui_stages_shared_pair_before_local_pin(self):
        source = (ROOT / "KagiStore/Features/Tools/PairingView.swift").read_text(
            encoding="utf-8"
        )
        save_pin = source.split("    private func savePin()", 1)[1].split(
            "\n}\n\nprivate struct PairingRemovalCandidate", 1
        )[0]
        self.assertLess(
            save_pin.index("try sharedStore.stage"),
            save_pin.index("try localTrustStore.save"),
        )
        self.assertIn("StoreError.rollbackFailed", save_pin)

    def test_shared_credential_removal_restores_on_partial_failure(self):
        source = (
            ROOT
            / "KagiStoreKit/Sources/Devices/Pairing/RemotePairingSharedCredentialStore.swift"
        ).read_text(encoding="utf-8")
        remove = source.split("    public func remove(deviceUDID:", 1)[1].split(
            "    public func trustStore()", 1
        )[0]
        self.assertIn("try trustStore.remove", remove)
        self.assertIn("try vault.store(previousRecord", remove)
        self.assertIn("try trustStore.save(previousPin)", remove)
        self.assertIn("StoreError.rollbackFailed", remove)

    def test_device_operations_are_scoped_to_the_selected_udid(self):
        controller = (
            ROOT
            / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("private func activeManager(for deviceUDID: String)", controller)
        self.assertIn("configuredUDID.caseInsensitiveCompare(deviceUDID) == .orderedSame", controller)
        for signature in (
            "func installPackage(",
            "func uninstallApplication(",
            "func installedApps(deviceUDID: String)",
        ):
            start = controller.index(signature)
            block = controller[start : start + 1800]
            self.assertIn("activeManager(for: deviceUDID)", block)
        self.assertIn("throw ControllerError.deviceMismatch", controller)

        pairing_ui = (ROOT / "KagiStore/Features/Tools/PairingView.swift").read_text(
            encoding="utf-8"
        )
        self.assertIn("providerStatus(\n                deviceUDID: record.deviceUDID)", pairing_ui)
        self.assertIn("deviceUDID: record.deviceUDID", pairing_ui)

    def test_reuses_live_session_only_when_staged_trust_material_matches(self):
        controller = (
            ROOT
            / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
        ).read_text(encoding="utf-8")
        start = controller.split("    func start(", 1)[1].split(
            "    func installPackage(", 1
        )[0]
        self.assertIn("loadPairingRecord(", start)
        self.assertIn(")) == pairingRecord", start)
        self.assertIn(")) == trustPin", start)
        self.assertIn("forces re-auth", start)

    
    def test_provider_blocks_new_install_until_interrupted_outcome_is_resolved(self):
        source = (
            ROOT / "Extensions/PacketTunnel/ProviderInstallOperation.swift"
        ).read_text(encoding="utf-8")
        start = source.split("    func start(", 1)[1].split(
            "    func cleanupInterruptedStaging(", 1
        )[0]
        can_install = source.split("    func canInstall()", 1)[1].split(
            "    func isBusy()", 1
        )[0]
        allowed_states = '["idle", "installed", "failed", "cancelled", "abandoned"]'
        self.assertIn(allowed_states, start)
        self.assertIn(allowed_states, can_install)

    def test_packet_interface_poisoned_on_protocol_metadata_mismatch(self):
        source = (
            ROOT
            / "KagiStoreKit/Sources/Devices/Communication/RemotePairingNetworkExtensionPacketInterface.swift"
        ).read_text(encoding="utf-8")
        consume = source.split("    private func consume(", 1)[1].split(
            "    }\n}\n/// Builds the IPv6 interface settings", 1
        )[0]
        self.assertIn("failPendingRead(InterfaceError.mismatchedProtocolMetadata)", consume)

    def test_uncertain_installproxy_outcome_stays_interrupted(self):
        client = (
            ROOT
            / "KagiStoreKit/Sources/Devices/Installation/RemoteServiceDiscoveryInstallationProxyClient.swift"
        ).read_text(encoding="utf-8")
        provider = (
            ROOT / "Extensions/PacketTunnel/ProviderInstallOperation.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("case outcomeUnknown(String)", client)
        self.assertIn("installCommandWasSent && !(error is CancellationError)", client)
        self.assertIn("case .outcomeUnknown(let detail) = error", provider)
        self.assertIn('state: "interrupted"', provider)
        self.assertIn("The device install outcome is unknown", provider)
        self.assertIn("case .outcomeUnknown = installError", client)

    def test_misagent_profile_management_is_wired_through_provider_and_ui(self):
        message = (
            ROOT
            / "KagiStoreKit/Sources/Devices/Communication/RemotePairingProviderMessage.swift"
        ).read_text(encoding="utf-8")
        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        controller = (
            ROOT / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
        ).read_text(encoding="utf-8")
        ui = (ROOT / "KagiStore/Features/Tools/PairingView.swift").read_text(encoding="utf-8")
        self.assertIn("case listProvisioningProfiles", message)
        self.assertIn("case installProvisioningProfile", message)
        self.assertIn("case removeProvisioningProfile", message)
        self.assertIn("RemotePairingProvisioningProfileSummary.maximumIPCCount", provider)
        self.assertIn("profile.signatureVerified, profile.isValid()", provider)
        self.assertIn("session.provisioningProfiles()", provider)
        self.assertIn("session.installProvisioningProfile(profile.rawData)", provider)
        self.assertIn("session.removeProvisioningProfile(identifier: identifier)", provider)
        misagent = (
            ROOT
            / "KagiStoreKit/Sources/Devices/Installation/RemoteServiceDiscoveryMisagentClient.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("maximumTotalReturnedProfileByteCount", misagent)
        self.assertIn("addingReportingOverflow(profile.count)", misagent)
        self.assertIn("func provisioningProfiles(", controller)
        self.assertIn("func installProvisioningProfile(", controller)
        self.assertIn("func removeProvisioningProfile(", controller)
        self.assertIn("Install Apple-issued profile…", ui)
        self.assertIn("Remove this provisioning profile?", ui)
        self.assertIn("This manages profiles already issued by Apple", ui)

    def test_provider_reconnect_attempts_terminal_remote_staging_cleanup(self):
        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        start = provider.split("override func startTunnel(", 1)[1].split(
            "override func stopTunnel(", 1
        )[0]
        self.assertIn("await installOperation.restore(for: session)", start)
        self.assertIn(
            "installOperation.cleanupInterruptedStaging(using: session)", start
        )
        self.assertLess(
            start.index("installOperation.restore(for: session)"),
            start.index("cleanupInterruptedStaging(using: session)"),
        )

    def test_provider_shutdown_revokes_the_full_packet_route(self):
        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        device_session = (
            ROOT / "KagiStoreKit/Sources/Devices/Communication/RemoteServiceDiscoveryDeviceSession.swift"
        ).read_text(encoding="utf-8")
        network_session = (
            ROOT / "KagiStoreKit/Sources/Devices/Communication/RemoteServiceDiscoveryNetworkSession.swift"
        ).read_text(encoding="utf-8")
        authorization = (
            ROOT / "KagiStoreKit/Sources/Devices/Communication/RemoteServiceDiscoveryConnectionPlan.swift"
        ).read_text(encoding="utf-8")

        self.assertGreaterEqual(provider.count("closeAndRevokeRoute()"), 2)
        self.assertIn("await session.closeAuthenticatedRoute()", device_session)
        self.assertIn("await routeAuthorization?.close()", network_session)
        self.assertIn("await lifecycle.close()", authorization)

    def test_install_cancellation_and_recovery_are_device_scoped(self):
        controller = (
            ROOT / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
        ).read_text(encoding="utf-8")
        cancellation = controller.split(
            "private func performCancellation(", 1
        )[1].split("private func stopAndConfirm(", 1)[0]
        recovery = controller.split(
            "func recoverInstallation(", 1
        )[1].split("func resolveInterruptedInstall(", 1)[0]
        self.assertIn("activeManager(for: deviceUDID)", cancellation)
        self.assertIn("stopAndConfirm(deviceUDID: deviceUDID)", cancellation)
        self.assertIn("stop(deviceUDID: deviceUDID)", controller)
        self.assertIn("activeManager(for: deviceUDID)", recovery)
        self.assertNotIn("activeManager()", recovery)
        self.assertIn("try journal.save(entry)", recovery)

    def test_interrupted_install_requires_explicit_user_resolution(self):
        protocol = (
            ROOT / "KagiStoreKit/Sources/Devices/Communication/RemotePairingProviderMessage.swift"
        ).read_text(encoding="utf-8")
        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        operation = (
            ROOT / "Extensions/PacketTunnel/ProviderInstallOperation.swift"
        ).read_text(encoding="utf-8")
        controller = (
            ROOT / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
        ).read_text(encoding="utf-8")
        pairing_ui = (
            ROOT / "KagiStore/Features/Tools/PairingView.swift"
        ).read_text(encoding="utf-8")

        self.assertIn("case resolveInterruptedInstall", protocol)
        self.assertIn("case .resolveInterruptedInstall:", provider)
        self.assertIn("func resolveInterrupted(", operation)
        self.assertIn('state = "abandoned"', operation)
        self.assertIn("func resolveInterruptedInstall(", controller)
        self.assertIn("I verified no installation is still running", pairing_ui)
        self.assertIn("final outcome remains unknown", pairing_ui)
        self.assertIn('isInstalling || recoveryEntry?.state == "interrupted"', pairing_ui)

    def test_device_link_preserves_trust_rotation_and_scopes_install(self):
        source = (
            ROOT / "KagiStore/Features/Devices/PacketTunnelDeviceLink.swift"
        ).read_text(encoding="utf-8")
        connect = source.split("    func connect(pairing:", 1)[1].split(
            "    func disconnect()", 1
        )[0]
        self.assertIn(
            "activeUDID.caseInsensitiveCompare(pairing.deviceUDID) != .orderedSame",
            connect,
        )
        self.assertIn("try await controller.start(", connect)
        self.assertNotIn("activeStatus", connect)
        self.assertNotIn("activeUDID.caseInsensitiveCompare(pairing.deviceUDID) == .orderedSame", connect)

        install = source.split("    func installPackage(at url:", 1)[1].split(
            "    func installedApps()", 1
        )[0]
        self.assertIn("let deviceUDID = try await controller.activeDeviceUDID()", install)
        self.assertIn(
            "controller.installPackage(at: url, deviceUDID: deviceUDID)",
            install,
        )


    def test_provider_uses_the_authenticated_peer_identifier_for_rsd(self):
        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        bootstrap = provider.split(
            "private func openAuthenticatedSession()", 1
        )[1]
        self.assertIn(
            "trustPin = try sharedStore.loadTrustPin(deviceUDID: deviceUDID)",
            bootstrap,
        )
        self.assertIn(
            "UUID(uuidString: trustPin.peerIdentifier)",
            bootstrap,
        )
        self.assertIn(
            "rsdPeerIdentifier: rsdPeerIdentifier",
            bootstrap,
        )
        self.assertNotIn("rsdPeerIdentifier: UUID()", bootstrap)
        self.assertIn("case invalidPeerIdentifier", provider)



    def test_self_pairing_discovers_the_exact_peer_before_starting_the_tunnel(self):
        discovery = (
            ROOT / "KagiStoreKit/Sources/Devices/Communication/DeviceDiscovery.swift"
        ).read_text(encoding="utf-8")
        self.assertIn('for key in ["identifier", "authTag", "ver", "model"]', discovery)
        self.assertIn("peerIdentifier: txt[\"identifier\"]", discovery)
        self.assertIn("func discover(\n        peerIdentifier: String", discovery)
        self.assertIn("DeviceDiscoverySnapshot.matchingPeerIdentifier", discovery)
        self.assertIn("case .ambiguousPeer", discovery)

        pairing_ui = (
            ROOT / "KagiStore/Features/Tools/PairingView.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("await connectAfterSelfPairing(pairingResult)", pairing_ui)
        self.assertIn("peerIdentifier: result.peerProof.peerIdentifier", pairing_ui)
        self.assertIn("RemotePairingPacketTunnelController().start(", pairing_ui)

    def test_discovered_peer_identity_is_checked_against_pin_at_each_boundary(self):
        bootstrap = (
            ROOT
            / "KagiStoreKit/Sources/Devices/Communication/RemotePairingDeviceSessionBootstrap.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("validateDiscoveredPeerIdentity(discoveredDevice, trustPin: pinned)", bootstrap)
        self.assertIn("BootstrapError.discoveredPeerIdentityMismatch", bootstrap)

        controller = (
            ROOT / "KagiStore/Features/Devices/RemotePairingPacketTunnelController.swift"
        ).read_text(encoding="utf-8")
        self.assertIn("device.peerIdentifier", controller)
        self.assertIn('"peerIdentifier": trustPin.peerIdentifier', controller)

        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        self.assertIn('static let peerIdentifier = "peerIdentifier"', provider)
        self.assertIn("configuredPeerUUID == rsdPeerIdentifier", provider)
        self.assertIn("peerIdentifier: configuredPeerIdentifier", provider)

    def test_packet_tunnel_clears_partial_network_settings_on_failure_and_stop(self):
        provider = (
            ROOT / "Extensions/PacketTunnel/RemotePairingPacketTunnelProvider.swift"
        ).read_text(encoding="utf-8")
        startup = provider.split("override func startTunnel(", 1)[1].split(
            "override func stopTunnel(", 1
        )[0]
        shutdown = provider.split("override func stopTunnel(", 1)[1].split(
            "override func handleAppMessage(", 1
        )[0]
        self.assertIn("await clearTunnelNetworkSettings()", startup)
        self.assertIn("await clearTunnelNetworkSettings()", shutdown)
        self.assertIn("setTunnelNetworkSettings(nil)", provider)
if __name__ == "__main__":
    unittest.main()
