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


if __name__ == "__main__":
    unittest.main()
